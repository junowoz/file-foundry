import AppKit
import SwiftUI

/// Live numbers of the current recording.
@MainActor
final class ScribeRecordingMeter: ObservableObject {
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var status = ScribeRecordingService.Status()
    private(set) var recordsComputer = true
    private(set) var recordsMicrophone = true

    func reset(computer: Bool, microphone: Bool) {
        recordsComputer = computer; recordsMicrophone = microphone
        elapsed = 0; status = .init()
    }
    func update(elapsed: TimeInterval, status: ScribeRecordingService.Status) {
        self.elapsed = elapsed.rounded(.down)
        if status != self.status { self.status = status }
    }
}

/// Shown above the library footer while recording: time, a level for each source and the stop button.
struct ScribeRecordingPanel: View {
    @ObservedObject var store: TranscribeStore
    @ObservedObject var meter: ScribeRecordingMeter

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.m) {
            switch store.recordingPhase {
            case .recording:
                Label { Text("Recording \(ScribeFormatters.duration(meter.elapsed))") } icon: {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                }
                .monospacedDigit().font(.headline)
                VStack(spacing: RackLayout.s) {
                    if meter.recordsComputer {
                        LevelRow(title: "Computer", symbol: "speaker.wave.2", level: meter.status.computerLevel, active: meter.status.computerActive)
                    }
                    if meter.recordsMicrophone {
                        LevelRow(title: "Microphone", symbol: "mic", level: meter.status.microphoneLevel, active: meter.status.microphoneActive)
                    }
                }
                Button { store.stopRecording() } label: { Text("Stop Recording").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            default:
                HStack(spacing: RackLayout.s) {
                    ProgressView().controlSize(.small)
                    Text(store.recordingPhase == .starting ? "Starting recording…" : "Saving recording…")
                }
            }
        }
        .padding(RackLayout.l).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5)).overlay(alignment: .top) { Divider() }
    }

    private struct LevelRow: View {
        let title: String, symbol: String, level: Float, active: Bool
        var body: some View {
            HStack(spacing: RackLayout.s) {
                Image(systemName: active ? symbol : "exclamationmark.triangle.fill")
                    .foregroundStyle(active ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    .frame(width: 18)
                Text(title).lineLimit(1)
                Spacer(minLength: RackLayout.s)
                if active {
                    Capsule().fill(.quaternary).frame(width: 72, height: 4)
                        .overlay(alignment: .leading) {
                            // Speech sits low on a linear scale, so show the square root.
                            Capsule().fill(.green).frame(width: 72 * CGFloat(min(1, max(0, level)).squareRoot()))
                        }
                } else {
                    Text("Reconnecting…").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(active ? "Recording" : "Reconnecting")
        }
    }
}

/// Menu bar item that exists only while recording, so a meeting can be stopped from any app or full-screen space.
@MainActor
final class RecordingMenuBarItem: NSObject {
    static let shared = RecordingMenuBarItem()
    private var item: NSStatusItem?
    private weak var store: TranscribeStore?

    func show(store: TranscribeStore) {
        guard item == nil else { return }
        self.store = store
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording meeting")
        item.button?.image = image?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        let menu = NSMenu()
        menu.addItem(withTitle: "Stop Recording", action: #selector(stop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open File Foundry", action: #selector(open), keyEquivalent: "").target = self
        item.menu = menu
        self.item = item
    }

    func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    @objc private func stop() {
        store?.stopRecording()
        // Bring up the preview of what was just recorded.
        MainWindow.open()
        NotificationCenter.default.post(name: .transcribeShow, object: nil)
    }
    @objc private func open() { MainWindow.open() }
}
