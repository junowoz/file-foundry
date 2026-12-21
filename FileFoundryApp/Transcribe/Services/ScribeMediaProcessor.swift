import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum ScribeMediaProcessor {
    // AssemblyAI accepts these formats directly, including codecs that AVFoundation cannot decode.
    static let supportedExtensions: Set<String> = [
        "3ga", "8svx", "aac", "ac3", "aif", "aiff", "alac", "amr", "ape", "au", "caf",
        "dss", "flac", "flv", "m4a", "m4b", "m4p", "m4r", "mp3", "mpga", "ogg", "oga",
        "mogg", "opus", "qcp", "tta", "voc", "wav", "wma", "wv", "webm", "mts", "m2ts",
        "ts", "mov", "mp2", "mp4", "m4v", "mxf"
    ]

    static var supportedContentTypes: [UTType] {
        supportedExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    static func supports(_ url: URL) -> Bool {
        url.isFileURL && supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func validateImport(_ url: URL) throws {
        guard supports(url) else {
            throw MediaError.unsupportedFormat
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isReadableKey])
        guard values.isRegularFile == true, values.isReadable != false else { throw MediaError.unreadableFile }
        guard let size = values.fileSize, size > 0 else { throw MediaError.emptyFile }
    }

    static func duration(of url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    static func prepareAudio(from inputURL: URL, in outputDirectory: URL) async throws -> URL {
        try validateImport(inputURL)
        // Upload the original file without quality loss or a local codec dependency.
        // CAF is created by the recorder and needs conversion before upload.
        guard inputURL.pathExtension.lowercased() == "caf" else { return inputURL }
        let asset = AVURLAsset(url: inputURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw MediaError.noAudio }
        let outputURL = outputDirectory.appending(path: "meeting-audio.m4a")
        try? FileManager.default.removeItem(at: outputURL)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw MediaError.cannotExport
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .m4a
        exporter.shouldOptimizeForNetworkUse = true
        await exporter.export()
        guard exporter.status == .completed else { throw exporter.error ?? MediaError.cannotExport }
        return outputURL
    }

    struct AudioTrack: Sendable {
        var url: URL
        /// Start time in seconds on a clock shared by all tracks.
        var offset: Double
        var isMicrophone = false
    }

    /// Mixes every track into one M4A, each at its own start time.
    static func mixAudio(tracks: [AudioTrack], outputURL: URL) async throws {
        let composition = AVMutableComposition()
        let earliest = tracks.map(\.offset).min() ?? 0
        // Two sources can add up past full scale; pieces of the same source never overlap.
        let volume: Float = Set(tracks.map(\.isMicrophone)).count > 1 ? 0.72 : 1
        var parameters: [AVMutableAudioMixInputParameters] = []
        for track in tracks {
            let asset = AVURLAsset(url: track.url)
            defer { withExtendedLifetime(asset) {} }
            guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first,
                  let targetTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let range = try await sourceTrack.load(.timeRange)
            try targetTrack.insertTimeRange(range, of: sourceTrack, at: CMTime(seconds: max(0, track.offset - earliest), preferredTimescale: 48_000))
            let input = AVMutableAudioMixInputParameters(track: targetTrack)
            input.setVolume(volume, at: .zero)
            parameters.append(input)
        }
        guard !parameters.isEmpty else { throw MediaError.noAudio }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        try await export(composition, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: outputURL, audioMix: mix)
    }

    /// Puts the mixed audio under the screen video. The picture is copied, not encoded again, when the pieces allow it.
    static func combineVideo(_ pieces: [(url: URL, offset: Double)], audioURL: URL, audioOffset: Double, outputURL: URL) async throws {
        let composition = AVMutableComposition()
        let audioAsset = AVURLAsset(url: audioURL)
        defer { withExtendedLifetime(audioAsset) {} }
        guard let targetVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first,
              let targetAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw MediaError.cannotExport }
        let start = min(audioOffset, pieces.map(\.offset).min() ?? audioOffset)
        // An empty composition track reports an unusable end time, so the end is tracked here.
        var end = CMTime.zero
        for piece in pieces.sorted(by: { $0.offset < $1.offset }) {
            // A track doesn't keep its asset alive; without this reference the insert below fails.
            let asset = AVURLAsset(url: piece.url)
            defer { withExtendedLifetime(asset) {} }
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let range = try await source.load(.timeRange)
            let at = max(CMTime(seconds: piece.offset - start, preferredTimescale: 48_000), end)
            try targetVideo.insertTimeRange(range, of: source, at: at)
            end = at + range.duration
        }
        try targetAudio.insertTimeRange(CMTimeRange(start: .zero, duration: try await audioAsset.load(.duration)), of: sourceAudio,
                                        at: CMTime(seconds: audioOffset - start, preferredTimescale: 48_000))
        do { try await export(composition, preset: AVAssetExportPresetPassthrough, type: .mov, to: outputURL) }
        catch { try await export(composition, preset: AVAssetExportPresetHighestQuality, type: .mov, to: outputURL) }
    }

    private static func export(_ asset: AVAsset, preset: String, type: AVFileType, to outputURL: URL, audioMix: AVAudioMix? = nil) async throws {
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else { throw MediaError.cannotExport }
        try? FileManager.default.removeItem(at: outputURL)
        exporter.audioMix = audioMix
        exporter.outputURL = outputURL
        exporter.outputFileType = type
        await exporter.export()
        guard exporter.status == .completed else { throw exporter.error ?? MediaError.cannotExport }
    }

    enum MediaError: LocalizedError {
        case noAudio, cannotExport, unsupportedFormat, unreadableFile, emptyFile
        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "Unsupported format. Choose an audio or video file, such as M4A, MP3, MP4, OGG, FLAC, or WAV."
            case .unreadableFile: "Couldn't open this file. Copy it to a local folder and try again."
            case .emptyFile: "This file is empty. Choose a file with audio."
            case .noAudio: "The selected file doesn't contain audio."
            case .cannotExport: "Couldn't prepare the audio for transcription."
            }
        }
    }
}
