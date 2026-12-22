@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import FileFoundry

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Feeds a tone to the writer the recorder uses. `finish: false` leaves the file as a crash would.
private func recordTone(_ url: URL, seconds: Int, at start: Double, finish: Bool = true) async throws -> ScribeTrackWriter {
    let writer = try ScribeTrackWriter(url: url, kind: .audio)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    for chunk in 0..<(seconds * 10) {
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        pcm.frameLength = 4_800
        for frame in 0..<4_800 { pcm.floatChannelData![0][frame] = Float(sin(2 * .pi * 440 * Double(frame) / 48_000)) * 0.2 }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: CMTime(seconds: start + Double(chunk) / 10, preferredTimescale: 48_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                             sampleCount: 4_800, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        let buffer = try #require(sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)
        writer.append(buffer, level: 0.2)
        try await Task.sleep(for: .milliseconds(4))
    }
    if finish { await writer.finish() }
    return writer
}

private func manifest(_ tracks: [ScribeRecordingManifest.Track]) -> ScribeRecordingManifest {
    ScribeRecordingManifest(title: "Weekly", startedAt: Date(timeIntervalSince1970: 1_790_000_000), tracks: tracks)
}

@Test func finishedRecordingIsSavedInDownloadsAndCleansUp() async throws {
    let directory = try temporaryDirectory(), downloads = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: downloads) }
    _ = try await recordTone(directory.appending(path: "system-1.mov"), seconds: 3, at: 100)
    // The computer audio stopped and came back four seconds later as a second track.
    _ = try await recordTone(directory.appending(path: "system-2.mov"), seconds: 2, at: 107)
    _ = try await recordTone(directory.appending(path: "microphone-1.mov"), seconds: 3, at: 100.5)
    try manifest([.init(file: "system-1.mov", kind: .system, offset: 100), .init(file: "system-2.mov", kind: .system, offset: 107),
                  .init(file: "microphone-1.mov", kind: .microphone, offset: 100.5)]).write(to: directory)

    let saved = try await ScribeRecordingFinalizer.finalize(directory: directory, saveTo: downloads)
    #expect(abs(saved.duration - 9) < 0.3)
    #expect(saved.savedCopies.count == 1 && saved.warning == nil)
    #expect(FileManager.default.fileExists(atPath: try #require(saved.savedCopies.first).path))
    saved.cleanUp()
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["meeting-audio.m4a"])
}

@Test func recordingSurvivesACrash() async throws {
    let root = try temporaryDirectory(), downloads = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: downloads) }
    let directory = root.appending(path: "meeting", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let writer = try await recordTone(directory.appending(path: "microphone-1.mov"), seconds: 14, at: 50, finish: false)
    try manifest([.init(file: "microphone-1.mov", kind: .microphone, offset: 50)]).write(to: directory)
    try await Task.sleep(for: .milliseconds(500))

    #expect(ScribeRecordingFinalizer.unfinished(in: root).map(\.lastPathComponent) == ["meeting"])
    let saved = try await ScribeRecordingFinalizer.finalize(directory: directory, saveTo: downloads)
    #expect(saved.duration >= 9)
    saved.cleanUp()
    #expect(ScribeRecordingFinalizer.unfinished(in: root).isEmpty)
    withExtendedLifetime(writer) {}
}

@MainActor @Test func recoveryAddsACrashedRecordingOnceAndLeavesRecordingAvailable() async throws {
    let library = try temporaryDirectory(), downloads = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: library); try? FileManager.default.removeItem(at: downloads) }
    let directory = library.appending(path: "Meetings/crashed", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    _ = try await recordTone(directory.appending(path: "microphone-1.mov"), seconds: 2, at: 50)
    let original = manifest([.init(file: "microphone-1.mov", kind: .microphone, offset: 50)])
    try original.write(to: directory)

    let store = TranscribeStore(storageDirectory: library, apiKeyOverride: "", resumePending: false, recordingsFolder: downloads)
    store.recoverUnfinishedRecordings()
    #expect(store.recordingPhase == .idle)
    for _ in 0..<200 where store.isRecovering { try await Task.sleep(for: .milliseconds(25)) }
    #expect(store.meetings.map(\.title) == ["Weekly"])
    #expect(store.meetings.first?.createdAt == original.startedAt)
    // Saved and playable, but nothing was queued or sent.
    #expect(store.meetings.first?.status == .ready && store.queuedCount == 0 && !store.isBusy)
    #expect(store.meetings.first?.savedCopies?.count == 1)
    #expect(ScribeRecordingFinalizer.unfinished(in: store.meetingsRoot).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).count == 1)
}

@Test func unusableRecordingFailsWithoutDeletingTheTracks() async throws {
    let directory = try temporaryDirectory(), downloads = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: downloads) }
    try Data("broken".utf8).write(to: directory.appending(path: "system-1.mov"))
    try manifest([.init(file: "system-1.mov", kind: .system, offset: 1)]).write(to: directory)
    await #expect(throws: ScribeRecordingService.RecordingError.self) {
        try await ScribeRecordingFinalizer.finalize(directory: directory, saveTo: downloads)
    }
    #expect(FileManager.default.fileExists(atPath: directory.appending(path: "system-1.mov").path))
}

@Test func savedCopiesNeverReplaceAFile() throws {
    let folder = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "source.m4a")
    try Data("new".utf8).write(to: source)
    try Data("old".utf8).write(to: folder.appending(path: "Meeting.m4a"))
    let copies = ScribeRecordingFinalizer.copyAll([source], named: "Meeting", to: folder)
    #expect(copies.map(\.lastPathComponent) == ["Meeting 2.m4a"])
    #expect(try Data(contentsOf: folder.appending(path: "Meeting.m4a")) == Data("old".utf8))
}

@Test func cameraFadesOnlyAfterThePointerRests() {
    var gate = FloatingCameraFadeGate()
    let dwell = FloatingCameraFadeGate.dwell
    #expect(gate.update(enabled: true, over: true, held: false, now: 10) == dwell && !gate.isFaded)
    // A drag restarts the wait.
    _ = gate.update(enabled: true, over: true, held: true, now: 11)
    _ = gate.update(enabled: true, over: true, held: false, now: 15)
    #expect(!gate.isFaded)
    #expect(gate.update(enabled: true, over: true, held: false, now: 15 + dwell) == nil && gate.isFaded)
    _ = gate.update(enabled: true, over: false, held: false, now: 20)
    #expect(!gate.isFaded)
    _ = gate.update(enabled: false, over: true, held: false, now: 30)
    #expect(gate.enteredAt == nil && !gate.isFaded)
}

/// Uses the real screen and computer audio, so it runs only on request: FILE_FOUNDRY_LIVE_RECORDING=1 swift test --filter live
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["FILE_FOUNDRY_LIVE_RECORDING"] == "1"))
func liveComputerAudioAndScreenRecording() async throws {
    let directory = try temporaryDirectory(), downloads = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: downloads) }
    let service = ScribeRecordingService()
    try await service.start(in: directory, title: "Live", computerAudio: true, microphone: false, screen: true)
    let player = Process()
    player.executableURL = URL(filePath: "/usr/bin/afplay")
    player.arguments = ["-v", "0.3", "/System/Library/Sounds/Submarine.aiff"]
    try player.run()
    var loudest: Float = 0
    for _ in 0..<24 {
        try await Task.sleep(for: .milliseconds(250))
        let status = service.tick()
        loudest = max(loudest, status.computerLevel)
        #expect(status.computerActive)
    }
    let saved = try await ScribeRecordingFinalizer.finalize(directory: try await service.stop(), saveTo: downloads)
    print("live:", saved.duration, loudest, saved.savedCopies.map(\.lastPathComponent), saved.warning ?? "no warning")
    #expect(saved.duration > 4 && loudest > 0 && saved.savedCopies.count == 2 && saved.warning == nil)
}
