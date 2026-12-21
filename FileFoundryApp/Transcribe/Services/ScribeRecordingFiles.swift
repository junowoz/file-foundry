import AppKit
import AVFoundation
import Foundation

/// Describes the raw tracks of a recording. It is on disk from the first second until the final file has been
/// checked, so a recording can be rebuilt after a crash, a power cut or a failed export.
struct ScribeRecordingManifest: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case system, microphone, screen }
    struct Track: Codable, Equatable, Sendable {
        var file: String
        var kind: Kind
        /// Host-clock time of the first sample, in seconds. Only differences between tracks matter.
        var offset: Double
    }
    static let fileName = "recording.json"

    var title: String
    var startedAt: Date
    var tracks: [Track] = []
    /// The raw tracks were already copied to Downloads after a failed export; a later attempt must not copy them again.
    var rawTracksCopied: Bool?

    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appending(path: Self.fileName), options: .atomic)
    }
    static func read(from directory: URL) throws -> ScribeRecordingManifest {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appending(path: fileName)))
    }
}

struct ScribeSavedRecording: Sendable {
    var title: String
    var startedAt: Date
    var audioURL: URL
    var duration: TimeInterval
    /// The copies in Downloads. Empty when that folder could not be written.
    var savedCopies: [URL]
    var warning: String?
    /// Raw tracks and the manifest. Deleted by `cleanUp` once the recording is in the library.
    var leftovers: [URL]

    func cleanUp() { for url in leftovers { try? FileManager.default.removeItem(at: url) } }
}

/// Turns raw tracks into the finished recording. Raw tracks are deleted only after the result was checked and is in the library.
enum ScribeRecordingFinalizer {
    static let folderName = "File Foundry Recordings"

    static func recordingsFolder() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appending(path: folderName, directoryHint: .isDirectory)
    }

    static func showFolder() {
        let folder = recordingsFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    static func title(for date: Date) -> String {
        "Meeting \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Meeting \(formatter.string(from: date))"
    }

    /// Recordings that were never finished: the folder still has its manifest.
    static func unfinished(in root: URL) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { FileManager.default.fileExists(atPath: $0.appending(path: ScribeRecordingManifest.fileName).path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func finalize(directory: URL, saveTo folder: URL) async throws -> ScribeSavedRecording {
        let fm = FileManager.default
        var manifest = try ScribeRecordingManifest.read(from: directory)
        var audio: [ScribeMediaProcessor.AudioTrack] = []
        var video: [(url: URL, offset: Double)] = []
        var expected = 0.0
        for track in manifest.tracks {
            let url = directory.appending(path: track.file)
            let duration = await ScribeMediaProcessor.duration(of: url)
            guard duration > 0 else { continue }
            switch track.kind {
            case .screen: video.append((url, track.offset))
            case .system, .microphone:
                audio.append(.init(url: url, offset: track.offset, isMicrophone: track.kind == .microphone))
                expected = max(expected, duration)
            }
        }
        let name = fileName(for: manifest.startedAt)
        guard let firstOffset = audio.map(\.offset).min() else {
            // Nothing to transcribe. A screen track may still hold the whole meeting, so hand it over.
            let copies = copyAll(video.map(\.url), named: name, to: folder)
            if copies.count == video.count { try? fm.removeItem(at: directory.appending(path: ScribeRecordingManifest.fileName)) }
            throw ScribeRecordingService.RecordingError.noAudio(savedCopies: copies)
        }

        let audioURL = directory.appending(path: "meeting-audio.m4a")
        do {
            try await ScribeMediaProcessor.mixAudio(tracks: audio, outputURL: audioURL)
            let result = await ScribeMediaProcessor.duration(of: audioURL)
            guard result >= expected - 2 else { throw ScribeMediaProcessor.MediaError.cannotExport }
        } catch {
            // The raw tracks stay in place and are copied out, so the meeting is safe whatever went wrong.
            let raw = audio.map(\.url) + video.map(\.url)
            let copies = manifest.rawTracksCopied == true ? [] : copyAll(raw, named: name, to: folder)
            if copies.count == raw.count { manifest.rawTracksCopied = true; try? manifest.write(to: directory) }
            throw ScribeRecordingService.RecordingError.mixFailed(savedCopies: copies)
        }

        var warning: String?
        var finished = [audioURL]
        if !video.isEmpty {
            let screenURL = directory.appending(path: "screen-recording.mov")
            do {
                try await ScribeMediaProcessor.combineVideo(video, audioURL: audioURL, audioOffset: firstOffset, outputURL: screenURL)
                finished.append(screenURL)
            } catch {
                finished += video.map(\.url)
                warning = "The screen video was saved without sound."
            }
        }
        let copies = copyAll(finished, named: name, to: folder)
        if copies.count < finished.count { warning = "Couldn't save a copy in Downloads. The recording is in the library." }

        let duration = await ScribeMediaProcessor.duration(of: audioURL)
        // The manifest goes last, so an interrupted cleanup is finished by the next launch.
        let leftovers = manifest.tracks.map { directory.appending(path: $0.file) }.filter { !finished.contains($0) }
            + [directory.appending(path: ScribeRecordingManifest.fileName)]
        return ScribeSavedRecording(title: manifest.title, startedAt: manifest.startedAt, audioURL: audioURL, duration: duration,
                                    savedCopies: copies, warning: warning, leftovers: leftovers)
    }

    /// Copies files without replacing anything. On APFS the copies are clones, so they are instant and take no space.
    static func copyAll(_ files: [URL], named name: String, to folder: URL) -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return files.compactMap { file in
            for attempt in 1...50 {
                let suffix = attempt == 1 ? "" : " \(attempt)"
                let target = folder.appending(path: "\(name)\(suffix).\(file.pathExtension)")
                if fm.fileExists(atPath: target.path) { continue }
                do { try fm.copyItem(at: file, to: target); return target } catch { return nil }
            }
            return nil
        }
    }
}
