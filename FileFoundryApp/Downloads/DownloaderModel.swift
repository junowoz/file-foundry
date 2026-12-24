import AppKit
import Foundation

struct DownloadItem: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case running(String, Double?)
        case done(URL)
        case failed(String)
        case cancelled

        var isFinished: Bool {
            switch self {
            case .done, .failed, .cancelled: true
            case .waiting, .running: false
            }
        }
    }

    let id = UUID()
    let url: URL
    let request: DownloadRequest
    var state = State.waiting

    var title: String {
        if case .done(let file) = state { return MediaDownloader.title(of: file) }
        return url.absoluteString
    }
}

/// The download queue of the Downloader rack. One download runs at a time.
@MainActor
final class DownloaderModel: ObservableObject {
    static let shared = DownloaderModel()
    static let folderKey = "downloads.folder"

    @Published private(set) var items: [DownloadItem] = []
    @Published var folder: URL {
        didSet { UserDefaults.standard.set(folder.path, forKey: Self.folderKey) }
    }
    private var current: (id: UUID, task: Task<Void, Never>)?

    init() {
        folder = UserDefaults.standard.string(forKey: Self.folderKey).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    var isBusy: Bool { items.contains { !$0.state.isFinished } }

    func add(_ url: URL, request: DownloadRequest) {
        items.insert(DownloadItem(url: url, request: request), at: 0)
        startNext()
    }

    func cancel(_ id: UUID) {
        if current?.id == id { current?.task.cancel() }
        set(id, .cancelled)
    }

    func retry(_ item: DownloadItem) {
        remove(item.id)
        add(item.url, request: item.request)
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id && $0.state.isFinished }
    }

    func clearFinished() { items.removeAll { $0.state.isFinished } }

    private func set(_ id: UUID, _ state: DownloadItem.State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }

    /// Progress can arrive after the download ended or was cancelled; it must not bring the row back to life.
    private func update(_ id: UUID, status: String, fraction: Double?) {
        guard let item = items.first(where: { $0.id == id }), !item.state.isFinished else { return }
        set(id, .running(status, fraction))
    }

    private func startNext() {
        // Newest rows are on top, so the oldest waiting one is the last.
        guard current == nil, let item = items.last(where: { $0.state == .waiting }) else { return }
        set(item.id, .running("Starting…", nil))
        let destination = folder
        current = (item.id, Task {
            do {
                let temp = try PrivateTemp.make()
                defer { try? FileManager.default.removeItem(at: temp) }
                let file = try await MediaDownloader.download(url: item.url, request: item.request, into: temp) { status, fraction in
                    Task { @MainActor [weak self] in self?.update(item.id, status: status, fraction: fraction) }
                }
                try Task.checkCancellation()
                let saved = try OutputPublisher.publish(staged: file, to: destination.appending(path: file.lastPathComponent))
                set(item.id, .done(saved))
            } catch where Task.isCancelled || error is CancellationError {
                set(item.id, .cancelled)
            } catch {
                set(item.id, .failed(error.localizedDescription))
            }
            current = nil
            startNext()
        })
    }
}
