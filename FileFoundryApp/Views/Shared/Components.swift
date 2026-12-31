import SwiftUI

extension View {
    /// Grouped surface used across the tool screens.
    func foundryCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
}

struct InlineMessage: View {
    var text: String
    var isError = true
    var body: some View {
        Label(text, systemImage: isError ? "exclamationmark.circle.fill" : "info.circle")
            .font(.callout)
            .foregroundStyle(isError ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Numbered files with arrows to change the order they are joined in.
struct JoinOrderList: View {
    var urls: [URL]
    /// Index of the file and -1 (earlier) or +1 (later).
    var onMove: (Int, Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(urls.enumerated()), id: \.element) { index, url in
                HStack(spacing: 8) {
                    Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button { onMove(index, -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0).help("Move earlier").accessibilityLabel("Move \(url.lastPathComponent) earlier")
                    Button { onMove(index, 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == urls.count - 1).help("Move later").accessibilityLabel("Move \(url.lastPathComponent) later")
                }
                .buttonStyle(.borderless).font(.callout)
            }
        }
    }
}
