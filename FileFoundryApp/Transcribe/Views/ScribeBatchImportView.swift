import SwiftUI

/// Asked when several files arrive at once: one transcript each, or all of them as one recording.
struct ScribeBatchImportView: View {
    @ObservedObject var store: TranscribeStore

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.l) {
            Text("Transcribe \(store.pendingBatch.count) files").font(.title2.bold())
            Text("Separately makes one transcript per file. All in one joins their audio in this order and makes a single transcript.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                JoinOrderList(urls: store.pendingBatch) { index, offset in
                    store.pendingBatch.swapAt(index, index + offset)
                }.padding(.trailing, RackLayout.s)
            }.frame(maxHeight: 260)
            HStack {
                Button("Cancel") { store.pendingBatch = [] }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Separately") { finish(store.importMedia) }
                Button("All in One") { finish(store.importJoined) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(RackLayout.xl)
        .frame(width: 480)
    }

    private func finish(_ start: ([URL]) -> Void) {
        let files = store.pendingBatch
        store.pendingBatch = []
        start(files)
    }
}
