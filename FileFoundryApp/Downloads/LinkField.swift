import AppKit
import SwiftUI

/// One field for a video link, with a Paste button and the rack's action. Return runs the action.
struct LinkField: View {
    var placeholder = "Paste a YouTube, Instagram, TikTok or X link"
    var actionTitle: String
    var restore: Binding<URL?> = .constant(nil)
    var action: (URL) -> Void

    @State private var text = ""

    private var link: URL? { MediaDownloader.link(from: text) }

    var body: some View {
        HStack(spacing: RackLayout.s) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
                .accessibilityLabel("Video link")
            Button("Paste") {
                if let pasted = NSPasteboard.general.string(forType: .string) { text = pasted }
            }
            Button(actionTitle, action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(link == nil)
        }
        .controlSize(.large)
        .onChange(of: restore.wrappedValue, initial: true) { _, url in
            guard let url else { return }
            if text.isEmpty { text = url.absoluteString }
            restore.wrappedValue = nil
        }
    }

    private func submit() {
        guard let link else { return }
        action(link)
        text = ""
    }
}
