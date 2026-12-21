import SwiftUI

struct ScribeRecordingSetupView: View {
    @ObservedObject var store: TranscribeStore
    @Binding var isPresented: Bool
    @AppStorage("transcribe.record-microphone") private var microphone = true
    @AppStorage("transcribe.record-screen") private var screen = false
    @State private var computerAllowed = ScribeRecordingPermissions.computerAudio
    @State private var microphoneAccess = ScribeRecordingPermissions.microphone
    @State private var askedForComputer = ScribeRecordingPermissions.askedForComputerAudio

    private var microphoneReady: Bool { microphone && microphoneAccess == .allowed }
    private var canStart: Bool { computerAllowed && (!microphone || microphoneReady) }

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.xl) {
            HStack(spacing: RackLayout.m) {
                Image(systemName: "record.circle").font(.system(size: 32)).foregroundStyle(.red).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RackLayout.xs) {
                    Text("New Recording").font(.title2.bold())
                    Text("Saved in Downloads, then transcribed.").foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                row("Computer audio", symbol: "speaker.wave.2", detail: computerAllowed ? "Meet, Zoom, browser and other apps" : "Needs Screen Recording access") {
                    if computerAllowed { allowed }
                    else if askedForComputer { Button("Reopen App") { ScribeRecordingPermissions.reopenApp() }.disabled(store.isBusy) }
                    else {
                        Button("Allow…") {
                            Task {
                                await ScribeRecordingPermissions.requestComputerAudio()
                                askedForComputer = true
                                refresh()
                            }
                        }
                    }
                }
                Divider()
                row("My microphone", symbol: "mic", detail: microphone && microphoneAccess != .allowed ? "Needs microphone access" : nil) {
                    if microphone, microphoneAccess != .allowed {
                        Button("Allow…") { Task { await ScribeRecordingPermissions.requestMicrophone(); refresh() } }
                    }
                    Toggle("My microphone", isOn: $microphone).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                row("Screen video", symbol: "display", detail: nil) {
                    Toggle("Screen video", isOn: $screen).toggleStyle(.switch).labelsHidden().disabled(!computerAllowed)
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: RackLayout.cornerRadius, style: .continuous))
            HStack {
                Button("Cancel") { isPresented = false }.keyboardShortcut(.cancelAction)
                Spacer()
                if !computerAllowed {
                    Button("Record Microphone Only") { start(computerAudio: false) }.disabled(!microphoneReady)
                }
                Button("Start Recording") { start(computerAudio: true) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canStart)
            }
        }
        .padding(RackLayout.xl).frame(width: 500)
        .task {
            // Access can be granted in System Settings while this sheet is open.
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var allowed: some View {
        Label("Allowed", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.green).font(.title3)
    }

    private func row(_ title: String, symbol: String, detail: String?, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: RackLayout.m) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: RackLayout.s)
            trailing()
        }
        .padding(.horizontal, RackLayout.l).frame(minHeight: 52)
    }

    private func refresh() {
        computerAllowed = ScribeRecordingPermissions.computerAudio
        microphoneAccess = ScribeRecordingPermissions.microphone
    }

    private func start(computerAudio: Bool) {
        store.startRecording(includeMicrophone: microphone, computerAudio: computerAudio, recordScreen: screen && computerAudio)
        isPresented = false
    }
}
