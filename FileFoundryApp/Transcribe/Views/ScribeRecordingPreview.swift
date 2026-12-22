import AVKit
import SwiftUI

/// A recording that was not transcribed yet: play it, see where it is, then transcribe it.
struct ScribeRecordingPreview: View {
    @ObservedObject var store: TranscribeStore
    let meeting: Meeting
    @State private var player: AVPlayer?
    @State private var aspect: CGFloat = 16 / 10

    private var isQueued: Bool { store.queuedMeetingIDs.contains(meeting.id) }
    /// The copy in Downloads that matches what is played, or the library file when that copy is gone.
    private var file: URL {
        let copies = (meeting.savedCopies ?? []).map { URL(filePath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        return copies.first { $0.pathExtension == meeting.mediaURL.pathExtension } ?? copies.first ?? meeting.mediaURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.l) {
            if let player {
                Group {
                    if meeting.hasVideo { ScribePlayer(player: player).aspectRatio(aspect, contentMode: .fit) }
                    else { ScribePlayer(player: player).frame(height: 48) }
                }
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: RackLayout.cornerRadius, style: .continuous))
            }
            HStack(spacing: RackLayout.m) {
                Image(systemName: meeting.hasVideo ? "film" : "waveform").foregroundStyle(.secondary).frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(file.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: RackLayout.s)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            .padding(.horizontal, RackLayout.l).frame(minHeight: 52)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: RackLayout.cornerRadius, style: .continuous))
            Button { player?.pause(); store.retry(meeting) } label: {
                Label(isQueued ? "Queued" : "Transcribe", systemImage: "text.quote")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(isQueued)
            Spacer(minLength: 0)
        }
        .padding(RackLayout.xl).frame(maxWidth: 740, alignment: .topLeading).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        guard player == nil else { return }
        let asset = AVURLAsset(url: meeting.mediaURL)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        if meeting.hasVideo, let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, segments) = try? await track.load(.naturalSize, .segments) {
            if size.width > 0, size.height > 0 { aspect = size.width / size.height }
            // The picture starts a moment after the sound, so time zero is black. Open on the first real frame.
            if let first = segments.first(where: { !$0.isEmpty })?.timeMapping.target.start {
                _ = await player.seek(to: first, toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 10))
            }
        }
        self.player = player
    }
}

/// The macOS player with its controls inside the picture; for audio it is just the control bar.
struct ScribePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
