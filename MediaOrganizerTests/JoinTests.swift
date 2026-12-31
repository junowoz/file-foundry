import Foundation
import Testing
@testable import FileFoundry

private func audioInfo(_ duration: Double, audio: String? = "aac") -> MediaInfo {
    var info = MediaInfo(kind: .audio, duration: duration)
    info.audioCodec = audio
    return info
}

/// A test tone (and optionally a picture) made with ffmpeg.
private func makeMedia(_ url: URL, seconds: Int, video: Bool = false) async throws {
    var arguments = ["-f", "lavfi", "-i", "sine=duration=\(seconds)"]
    if video { arguments = ["-f", "lavfi", "-i", "testsrc=duration=\(seconds):size=320x240"] + arguments + ["-shortest"] }
    let made = try await ProcessRunner.run(ToolLocator.locate("ffmpeg")!, arguments + [url.path])
    #expect(made.succeeded, "\(made.stderrTail)")
}

@Test func joinPlanListsEveryInputInOrder() {
    let inputs = [JoinInput(url: URL(filePath: "/tmp/b c.m4a"), info: audioInfo(3)),
                  JoinInput(url: URL(filePath: "/tmp/a.ogg"), info: audioInfo(4))]
    let plan = ConversionPlanner.join(preset: .audioMP3, inputs: inputs, output: URL(filePath: "/tmp/o.mp3"))
    let arguments = plan.steps[0].arguments
    #expect(plan.problem == nil)
    #expect(plan.duration == 7)
    #expect(arguments.filter { $0.hasPrefix("/tmp/") } == ["/tmp/b c.m4a", "/tmp/a.ogg", "/tmp/o.mp3"])
    #expect(arguments.contains { $0.hasSuffix("concat=n=2:v=0:a=1[joined]") })
    #expect(arguments.contains("-n"))
}

@Test func joinRefusesAFileWithoutSound() {
    let inputs = [JoinInput(url: URL(filePath: "/tmp/a.m4a"), info: audioInfo(3)),
                  JoinInput(url: URL(filePath: "/tmp/mute.mp4"), info: audioInfo(3, audio: nil))]
    let plan = ConversionPlanner.joinedSpeech(inputs: inputs, output: URL(filePath: "/tmp/o.mp3"))
    #expect(plan.problem?.contains("mute.mp4") == true)
}

@Test func filesMoveOnlyAmongTheirOwnKind() {
    var queue = MediaQueue()
    let added = queue.add(["a.mp3", "clip.mp4", "b.mp3"].map { URL(filePath: "/tmp/\($0)") })
    for (item, kind) in zip(added, [ContentKind.audio, .video, .audio]) { queue.setProbed(item.id, info: MediaInfo(kind: kind), bytes: 1) }
    queue.move(added[2].id, by: -1)
    #expect(queue.items.map(\.url.lastPathComponent) == ["b.mp3", "clip.mp4", "a.mp3"])
    queue.move(added[2].id, by: -1)
    #expect(queue.items(of: .audio).map(\.url.lastPathComponent) == ["b.mp3", "a.mp3"])
}

@Test(.enabled(if: ToolLocator.locate("ffmpeg") != nil))
func differentFormatsBecomeOneFileAsLongAsBoth() async throws {
    let root = try PrivateTemp.make()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appending(path: "one.wav"), second = root.appending(path: "two.mp4")
    try await makeMedia(first, seconds: 2)
    try await makeMedia(second, seconds: 3, video: true)
    var inputs: [JoinInput] = []
    for url in [first, second] { inputs.append(JoinInput(url: url, info: await MediaProbe.probe(url))) }
    let temp = try PrivateTemp.make()
    let plan = ConversionPlanner.join(preset: .audioAAC, inputs: inputs, output: MediaRunner.stagedURL(tempDir: temp, ext: "m4a"))
    let result = try await MediaRunner.run(plan: plan, originalBytes: 1, input: first, output: root.appending(path: "one (joined).m4a"),
                                           tempDir: temp, handle: ProcessHandle()) { _ in }
    let info = await MediaProbe.probe(result.outputURL)
    #expect(info.kind == .audio)
    #expect(abs(info.duration - 5) < 0.3, "\(info.duration)")
}

@MainActor @Test func severalFilesWaitForAChoiceAndOneDoesNot() throws {
    let root = try PrivateTemp.make()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TranscribeStore(storageDirectory: root, apiKeyOverride: "test-key", resumePending: false)
    store.requestImport([root.appending(path: "Audio 10.mp3"), root.appending(path: "Audio 2.mp3")])
    #expect(store.pendingBatch.map(\.lastPathComponent) == ["Audio 2.mp3", "Audio 10.mp3"])
    #expect(store.meetings.isEmpty && !store.isBusy)
}
