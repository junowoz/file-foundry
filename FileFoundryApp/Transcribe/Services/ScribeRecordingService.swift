@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import CoreGraphics
import Foundation

/// Records computer audio, the microphone and optionally the screen into separate raw tracks.
/// If macOS stops a source (display change, sleep, a headset that disconnects), the other sources keep going and the
/// stopped one is started again as a new track. Nothing recorded is ever deleted here.
@MainActor
final class ScribeRecordingService {
    struct Status: Equatable {
        var computerLevel: Float = 0
        var microphoneLevel: Float = 0
        var computerActive = false
        var microphoneActive = false
    }

    /// The user stopped the capture from the macOS menu bar.
    var onStoppedByUser: (() -> Void)?

    private var directory: URL?
    private var manifest: ScribeRecordingManifest?
    private var recordsComputer = false
    private var recordsMicrophone = false
    private var recordsScreen = false
    private var system: SystemSegment?
    private var microphone: MicrophoneSegment?
    private var closing: [Task<Void, Never>] = []
    private var trackCount = 0
    private var systemRetry = Retry()
    private var microphoneRetry = Retry()
    private var systemRestart: Task<Void, Never>?
    private var microphoneRestart: Task<Void, Never>?
    private var isStopping = false
    private var activity: NSObjectProtocol?

    /// Waits longer after each failed attempt; a working source resets it.
    private struct Retry {
        var delay = 1.0
        var nextAt = Date.distantPast
        mutating func failed() { nextAt = Date().addingTimeInterval(delay); delay = min(delay * 2, 30) }
        mutating func reset() { delay = 1 }
    }

    func start(in directory: URL, title: String, computerAudio: Bool, microphone wantsMicrophone: Bool, screen: Bool) async throws {
        guard self.directory == nil else { throw RecordingError.alreadyRecording }
        guard computerAudio || wantsMicrophone else { throw RecordingError.permissionDenied }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < 500_000_000 { throw RecordingError.diskFull }

        let manifest = ScribeRecordingManifest(title: title, startedAt: Date())
        try manifest.write(to: directory)
        self.manifest = manifest
        self.directory = directory
        recordsComputer = computerAudio
        recordsMicrophone = wantsMicrophone
        recordsScreen = screen && computerAudio
        do {
            // The microphone first: it starts at once, while ScreenCaptureKit can take a second.
            if wantsMicrophone { try await startMicrophone() }
            if computerAudio { try await startSystem() }
        } catch {
            _ = await closeTracks()
            // Nothing worth keeping was recorded yet: the start failed in front of the user.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting")
    }

    /// Stops every source and closes the files. The folder is ready for `ScribeRecordingFinalizer`.
    func stop() async throws -> URL {
        guard directory != nil else { throw RecordingError.notRecording }
        return await closeTracks()
    }

    /// Called about four times a second: reads the levels and restarts a source that died.
    func tick() -> Status {
        guard directory != nil, !isStopping else { return Status() }
        let now = Date()
        let status = Status(
            computerLevel: system?.audio.takeLevel() ?? 0, microphoneLevel: microphone?.writer.takeLevel() ?? 0,
            computerActive: Self.isAlive(system?.audio, since: system?.startedAt, now: now),
            microphoneActive: Self.isAlive(microphone?.writer, since: microphone?.startedAt, now: now))
        if status.computerActive { systemRetry.reset() }
        if status.microphoneActive { microphoneRetry.reset() }
        if recordsComputer, !status.computerActive, systemRestart == nil, now >= systemRetry.nextAt {
            systemRetry.failed()
            systemRestart = Task {
                retireSystem()
                try? await startSystem()
                systemRestart = nil
            }
        }
        if recordsMicrophone, !status.microphoneActive, microphoneRestart == nil, now >= microphoneRetry.nextAt {
            microphoneRetry.failed()
            microphoneRestart = Task {
                retireMicrophone()
                try? await startMicrophone()
                microphoneRestart = nil
            }
        }
        return status
    }

    /// A source counts as working while samples keep arriving. A new one gets ten seconds to deliver the first.
    private static func isAlive(_ writer: ScribeTrackWriter?, since start: Date?, now: Date) -> Bool {
        guard let writer, let start, !writer.failed else { return false }
        return now.timeIntervalSince(writer.lastSampleAt ?? start) < 10
    }

    // MARK: Sources

    private func startSystem() async throws {
        guard let directory else { return }
        let content: SCShareableContent
        let lookup = Task { UncheckedBox(try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) }
        do { content = try await value(of: lookup, within: Self.timeout).value }
        catch let error as SCStreamError where error.code == .userDeclined { throw RecordingError.permissionDenied }
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { throw RecordingError.noDisplay }
        guard !isStopping else { return }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
        if recordsScreen {
            let scale = min(1, min(1_920.0 / Double(display.width), 1_080.0 / Double(display.height)))
            configuration.width = max(2, Int(Double(display.width) * scale) / 2 * 2)
            configuration.height = max(2, Int(Double(display.height) * scale) / 2 * 2)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            configuration.queueDepth = 6
            configuration.showsCursor = true
        } else {
            // Only the audio is used, so ask for the smallest picture once a second instead of full HD at 30 fps.
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        }

        trackCount += 1
        let audioName = "system-\(trackCount).mov"
        let audio = try ScribeTrackWriter(url: directory.appending(path: audioName), kind: .audio)
        register(audio, file: audioName, kind: .system, in: directory)
        var video: ScribeTrackWriter?
        if recordsScreen {
            let videoName = "screen-\(trackCount).mov"
            let writer = try ScribeTrackWriter(url: directory.appending(path: videoName), kind: .video(width: configuration.width, height: configuration.height))
            register(writer, file: videoName, kind: .screen, in: directory)
            video = writer
        }
        let segment = SystemSegment(audio: audio, video: video)
        segment.onStop = { [weak self, weak segment] byUser in
            Task { @MainActor in
                guard let self, let segment, self.system === segment else { return }
                self.retireSystem()
                if byUser { self.onStoppedByUser?() }
            }
        }
        // The whole display, including the floating camera, so it shows up in the video.
        let filter = UncheckedBox(SCContentFilter(display: display, excludingWindows: []))
        let settings = UncheckedBox(configuration)
        try await launch(Task { try await segment.start(filter: filter.value, configuration: settings.value) }, close: segment.close)
        // The recording may have been stopped while ScreenCaptureKit was starting.
        guard !isStopping else { await segment.close(); return }
        system = segment
    }

    private func startMicrophone() async throws {
        guard let directory else { return }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw RecordingError.noMicrophone }
        trackCount += 1
        let name = "microphone-\(trackCount).mov"
        let writer = try ScribeTrackWriter(url: directory.appending(path: name), kind: .audio)
        register(writer, file: name, kind: .microphone, in: directory)
        let segment = try MicrophoneSegment(device: device, writer: writer)
        try await launch(Task { await segment.start() }, close: segment.close)
        guard !isStopping else { await segment.close(); return }
        microphone = segment
    }

    private func retireSystem() {
        guard let segment = system else { return }
        system = nil
        closing.append(Task { await close(segment.close) })
    }

    private func retireMicrophone() {
        guard let segment = microphone else { return }
        microphone = nil
        closing.append(Task { await close(segment.close) })
    }

    /// macOS can take forever to start or stop a source, for example when a display or headset disappears.
    /// Everything here is bounded: the files are written in fragments, so they stay usable without a clean close.
    private static let timeout = 8.0

    private func launch(_ start: Task<Void, any Error>, close: @escaping @Sendable () async -> Void) async throws {
        do { try await value(of: start, within: Self.timeout) } catch {
            // It may still start later, when nobody owns it any more.
            Task { if (try? await start.value) != nil { await close() } }
            throw error
        }
    }

    private func close(_ close: @escaping @Sendable () async -> Void) async {
        try? await value(of: Task { await close() }, within: Self.timeout)
    }

    /// Adds the track to the manifest when its first sample arrives, because only then is its start time known.
    private func register(_ writer: ScribeTrackWriter, file: String, kind: ScribeRecordingManifest.Kind, in folder: URL) {
        writer.onFirstSample = { [weak self] offset in
            Task { @MainActor in self?.add(.init(file: file, kind: kind, offset: offset), in: folder) }
        }
    }

    private func add(_ track: ScribeRecordingManifest.Track, in folder: URL) {
        guard let directory, directory == folder, manifest?.tracks.contains(where: { $0.file == track.file }) == false else { return }
        manifest?.tracks.append(track)
        try? manifest?.write(to: directory)
    }

    private func closeTracks() async -> URL {
        let folder = directory!
        isStopping = true
        await systemRestart?.value
        await microphoneRestart?.value
        recordsComputer = false; recordsMicrophone = false
        retireSystem(); retireMicrophone()
        for task in closing { await task.value }
        // Lets the last first-sample callbacks reach the manifest before it is read.
        await Task.yield()
        try? manifest?.write(to: folder)
        directory = nil; manifest = nil; closing = []; trackCount = 0
        isStopping = false
        systemRetry = Retry(); microphoneRetry = Retry()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        return folder
    }

    enum RecordingError: LocalizedError {
        case permissionDenied, noDisplay, noMicrophone, notRecording, alreadyRecording, cannotWrite, diskFull, timedOut
        case noAudio(savedCopies: [URL]), mixFailed(savedCopies: [URL])
        var errorDescription: String? {
            switch self {
            case .permissionDenied: "macOS didn't allow recording computer audio. Open New Recording again and choose Allow."
            case .noDisplay: "No display is available for recording."
            case .noMicrophone: "No microphone is available."
            case .notRecording: "No recording is in progress."
            case .alreadyRecording: "A recording is already in progress."
            case .cannotWrite: "The recording file couldn't be created."
            case .timedOut: "macOS didn't start the audio capture in time. Try again."
            case .diskFull: "There isn't enough free disk space to record safely. Free at least 500 MB and try again."
            case .noAudio(let copies):
                copies.isEmpty ? "The recording ended without usable audio."
                    : "The recording has no audio. The screen video was saved in Downloads."
            case .mixFailed(let copies):
                copies.isEmpty ? "The audio couldn't be combined. The original tracks were kept, and File Foundry tries again the next time it opens."
                    : "The audio couldn't be combined. The original tracks were saved in Downloads, and File Foundry tries again the next time it opens."
            }
        }
    }
}

/// Carries framework objects that are only handed over, never shared.
private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// The task's result, or `timedOut` when it takes longer. The task itself keeps running.
private func value<T: Sendable>(of task: Task<T, any Error>, within seconds: Double) async throws -> T {
    let (stream, continuation) = AsyncThrowingStream<T, any Error>.makeStream()
    Task {
        do { continuation.yield(try await task.value); continuation.finish() } catch { continuation.finish(throwing: error) }
    }
    let timer = Task {
        try await Task.sleep(for: .seconds(seconds))
        continuation.finish(throwing: ScribeRecordingService.RecordingError.timedOut)
    }
    defer { timer.cancel() }
    for try await value in stream { return value }
    throw ScribeRecordingService.RecordingError.timedOut
}

// MARK: - Segments

private final class SystemSegment: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let audio: ScribeTrackWriter
    let video: ScribeTrackWriter?
    let startedAt = Date()
    var onStop: (@Sendable (_ byUser: Bool) -> Void)?
    private let queue = DispatchQueue(label: "com.junowoz.filefoundry.transcribe.capture", qos: .userInitiated)
    private var stream: SCStream?

    init(audio: ScribeTrackWriter, video: ScribeTrackWriter?) { self.audio = audio; self.video = video }

    func start(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        if video != nil { try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) }
        try await stream.startCapture()
        self.stream = stream
    }

    func close() async {
        try? await stream?.stopCapture()
        stream = nil
        await withCheckedContinuation { done in queue.async { done.resume() } }
        await audio.finish()
        await video?.finish()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop?((error as? SCStreamError)?.code == .userStopped)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard buffer.isValid else { return }
        switch type {
        case .audio: audio.append(buffer, level: Self.peak(of: buffer))
        case .screen: if Self.isCompleteFrame(buffer) { video?.append(buffer) }
        default: break
        }
    }

    /// Idle frames carry no picture, and appending one would make the video writer fail.
    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: raw) == .complete && buffer.imageBuffer != nil
    }

    /// ScreenCaptureKit delivers 32-bit float samples. A sparse look is enough for a level meter.
    private static func peak(of buffer: CMSampleBuffer) -> Float {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return 0 }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length, totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer else { return 0 }
        return pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { samples in
            stride(from: 0, to: length / 4, by: 16).reduce(Float(0)) { max($0, abs(samples[$1])) }
        }
    }
}

private final class MicrophoneSegment: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let writer: ScribeTrackWriter
    let startedAt = Date()
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.junowoz.filefoundry.transcribe.microphone", qos: .userInitiated)

    init(device: AVCaptureDevice, writer: ScribeTrackWriter) throws {
        self.writer = writer
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw ScribeRecordingService.RecordingError.noMicrophone }
        session.addInput(input)
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
    }

    func start() async {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning(); done.resume() }
        }
    }

    func close() async {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning(); done.resume() }
        }
        await withCheckedContinuation { done in queue.async { done.resume() } }
        await writer.finish()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let decibels = connection.audioChannels.map(\.peakHoldLevel).max() ?? -160
        writer.append(buffer, level: pow(10, decibels / 20), clock: session.synchronizationClock)
    }
}
