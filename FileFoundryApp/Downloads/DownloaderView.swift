import AppKit
import SwiftUI

/// The Downloader rack: one link field, the format and quality, and the list of downloads.
struct DownloaderView: View {
    @ObservedObject var model: DownloaderModel
    @AppStorage("downloads.format") private var format = DownloadFormat.mp4
    @AppStorage("downloads.video-quality") private var videoQuality = VideoQuality.best
    @AppStorage("downloads.audio-quality") private var audioQuality = AudioQuality.high
    @State private var showOptions = false

    private var request: DownloadRequest {
        format == .mp4 ? .video(videoQuality) : .audio(audioQuality)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: RackLayout.m) {
                LinkField(actionTitle: "Download") { model.add($0, request: request) }
                HStack(spacing: RackLayout.l) {
                    Picker("Format", selection: $format) {
                        ForEach(DownloadFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    if format == .mp4 {
                        Picker("Quality", selection: $videoQuality) {
                            ForEach(VideoQuality.allCases) { Text($0.title).tag($0) }
                        }
                        .fixedSize()
                    } else {
                        Picker("Quality", selection: $audioQuality) {
                            ForEach(AudioQuality.allCases) { Text($0.title).tag($0) }
                        }
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(RackLayout.l)
            Divider()
            if model.items.isEmpty {
                RackEmptyState(symbol: "arrow.down.circle", title: "Download Videos",
                               message: "Paste a link above to save it as MP4 or MP3.")
            } else {
                List(model.items) { item in
                    DownloadRow(model: model, item: item)
                }
                .listStyle(.inset)
            }
            RackStatusBar(status: model.isBusy ? "Downloading…" : "Saves to \(model.folder.lastPathComponent)") {
                if model.items.contains(where: { $0.state.isFinished }) {
                    Button("Clear Finished") { model.clearFinished() }.controlSize(.small)
                }
            }
        }
        .navigationTitle("Downloader")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showOptions = true } label: { Label("Downloader Options", systemImage: "gearshape") }
                    .help("Download folder and browser sign-in")
            }
        }
        .sheet(isPresented: $showOptions) { DownloaderOptionsView(model: model, isPresented: $showOptions) }
    }
}

private struct DownloadRow: View {
    @ObservedObject var model: DownloaderModel
    let item: DownloadItem

    var body: some View {
        HStack(spacing: RackLayout.m) {
            VStack(alignment: .leading, spacing: RackLayout.xs) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                detail
            }
            Spacer(minLength: RackLayout.s)
            actions
        }
        .padding(.vertical, RackLayout.xs)
    }

    @ViewBuilder private var detail: some View {
        switch item.state {
        case .waiting:
            caption("\(item.request.label) · Waiting")
        case .running(let status, let fraction):
            if let fraction {
                ProgressView(value: fraction).accessibilityLabel(status)
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel(status)
            }
            caption("\(item.request.label) · \(status)")
        case .done: caption(item.request.label)
        case .failed(let message): Text(message).font(.callout).foregroundStyle(.red)
        case .cancelled: caption("\(item.request.label) · Canceled")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .waiting, .running:
            Button("Cancel") { model.cancel(item.id) }
        case .done(let file):
            Button("Transcribe") {
                NotificationCenter.default.post(name: .transcribeShow, object: nil)
                TranscribeStore.shared.importMedia(file)
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        case .failed, .cancelled:
            Button("Try Again") { model.retry(item) }
        }
    }
}

private struct DownloaderOptionsView: View {
    @ObservedObject var model: DownloaderModel
    @Binding var isPresented: Bool
    @AppStorage(CookieBrowser.defaultsKey) private var browser = CookieBrowser.none

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.l) {
            Form {
                LabeledContent("Save to") {
                    HStack {
                        Text(model.folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                        Button("Choose Folder") { chooseFolder() }
                    }
                }
                Picker("Sign in with", selection: $browser) {
                    ForEach(CookieBrowser.allCases) { Text($0.title).tag($0) }
                }
                Text("For private posts, File Foundry can use the account already signed in to your browser. macOS may ask for permission.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { isPresented = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(RackLayout.l)
        .frame(width: 480)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = model.folder
        panel.presentAsSheet { ok in
            if ok, let url = panel.url { model.folder = url }
        }
    }
}
