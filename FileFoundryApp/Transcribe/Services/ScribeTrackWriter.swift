@preconcurrency import AVFoundation
import Foundation

/// Writes one uninterrupted stretch of audio or video to a QuickTime file.
/// The file is written in fragments, so everything up to the last few seconds stays readable even if the app
/// or the Mac stops without closing it. `append` runs on one capture queue; `finish` runs after that queue drained.
final class ScribeTrackWriter: @unchecked Sendable {
    enum Kind { case audio, video(width: Int, height: Int) }
    static let fragmentSeconds = 5.0

    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let lock = NSLock()
    private var started = false
    private var lastSample: Date?
    private var level: Float = 0
    /// Called once with the time of the first sample on the host clock.
    var onFirstSample: (@Sendable (Double) -> Void)?

    init(url: URL, kind: Kind) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        switch kind {
        case .audio:
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
        case .video(let width, let height):
            input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
            ])
        }
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: Self.fragmentSeconds, preferredTimescale: 600)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw ScribeRecordingService.RecordingError.cannotWrite }
        writer.add(input)
    }

    var hasSamples: Bool { lock.withLock { started } }
    var lastSampleAt: Date? { lock.withLock { lastSample } }
    var failed: Bool { writer.status == .failed }
    /// Loudest value since the last call, 0...1.
    func takeLevel() -> Float { lock.withLock { defer { level = 0 }; return level } }

    /// `clock` is the clock the sample times use when it is not the host clock (microphones have their own).
    func append(_ buffer: CMSampleBuffer, level newLevel: Float = 0, clock: CMClock? = nil) {
        guard writer.status != .failed, writer.status != .cancelled, writer.status != .completed else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isValid else { return }
        if !hasSamples {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: time)
            let host = clock.map { CMSyncConvertTime(time, from: $0, to: CMClockGetHostTimeClock()) } ?? time
            lock.withLock { started = true }
            onFirstSample?(host.seconds)
        }
        if input.isReadyForMoreMediaData, input.append(buffer) {
            lock.withLock { lastSample = Date(); level = max(level, newLevel) }
        }
    }

    /// Closes the file. A failure is not thrown: the fragments already on disk are still usable.
    func finish() async {
        guard hasSamples, writer.status == .writing else { return }
        input.markAsFinished()
        await writer.finishWriting()
    }
}
