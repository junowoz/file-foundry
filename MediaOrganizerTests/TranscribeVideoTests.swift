import Foundation
import Testing
@testable import FileFoundry

/// Answers AssemblyAI requests locally, so nothing leaves the Mac.
private final class FakeAssemblyAI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host()?.hasSuffix("assemblyai.com") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path()
        let body = if path.hasSuffix("/upload") {
            #"{"upload_url":"https://api.assemblyai.com/fake"}"#
        } else if request.httpMethod == "POST" {
            #"{"id":"fake","status":"queued"}"#
        } else {
            #"{"id":"fake","status":"completed","text":"hello"}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite(.serialized) struct TranscribeVideoTests {
    private func makeStore(_ root: URL) -> TranscribeStore {
        URLProtocol.registerClass(FakeAssemblyAI.self)
        let defaults = UserDefaults(suiteName: "TranscribeVideoTests-\(UUID().uuidString)")!
        let store = TranscribeStore(storageDirectory: root, apiKeyOverride: "test-key", resumePending: false, defaults: defaults)
        store.settings.generateSummary = false
        store.settings.deleteRemoteAfterSave = false
        return store
    }

    private func finish(_ store: TranscribeStore) async throws {
        for _ in 0..<1_200 where store.isBusy || store.queuedCount > 0 { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test(.enabled(if: ToolLocator.locate("ffmpeg") != nil))
    func videoBecomesAMonoMP3AndTheOriginalStays() async throws {
        let root = try PrivateTemp.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appending(path: "clip.mp4")
        let made = try await ProcessRunner.run(ToolLocator.locate("ffmpeg")!, [
            "-f", "lavfi", "-i", "testsrc=duration=2:size=320x240", "-f", "lavfi", "-i", "sine=duration=2",
            "-shortest", "-c:v", "libx264", "-c:a", "aac", video.path])
        #expect(made.succeeded)
        let store = makeStore(root.appending(path: "library"))
        store.importMedia(video)
        try await finish(store)

        let meeting = try #require(store.meetings.first)
        #expect(meeting.status == .completed, "\(meeting.errorMessage ?? "")")
        #expect(meeting.title == "clip")
        #expect(meeting.sourcePath.hasSuffix("/source.mp3"))
        #expect(meeting.originalPath == video.path)
        #expect(FileManager.default.fileExists(atPath: video.path))
        let info = await MediaProbe.probe(URL(filePath: meeting.sourcePath))
        #expect(info.kind == .audio && info.audioCodec == "mp3")
        #expect(try FileManager.default.contentsOfDirectory(atPath: meeting.outputDirectory).filter { $0.hasPrefix("source") } == ["source.mp3"])
    }

    @Test(.enabled(if: ToolLocator.locate("ffmpeg") != nil))
    func severalFilesBecomeOneTranscript() async throws {
        let root = try PrivateTemp.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [root.appending(path: "one.wav"), root.appending(path: "two.wav")]
        for file in files {
            let made = try await ProcessRunner.run(ToolLocator.locate("ffmpeg")!, ["-f", "lavfi", "-i", "sine=duration=2", file.path])
            #expect(made.succeeded)
        }
        let store = makeStore(root.appending(path: "library"))
        store.importJoined(files)
        try await finish(store)

        #expect(store.meetings.count == 1)
        let meeting = try #require(store.meetings.first)
        #expect(meeting.status == .completed, "\(meeting.errorMessage ?? "")")
        #expect(meeting.title == "one + 1 more")
        #expect(meeting.originalPath == nil)
        let info = await MediaProbe.probe(URL(filePath: meeting.sourcePath))
        #expect(info.audioCodec == "mp3" && abs(info.duration - 4) < 0.3)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILE_FOUNDRY_LIVE_DOWNLOAD"] != nil))
    func liveLinkIsDownloadedAndTranscribed() async throws {
        let url = try #require(MediaDownloader.link(from: ProcessInfo.processInfo.environment["FILE_FOUNDRY_LIVE_DOWNLOAD"] ?? ""))
        let root = try PrivateTemp.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(root)
        store.importLink(url)
        try await finish(store)

        let meeting = try #require(store.meetings.first, "\(store.alertMessage ?? "")")
        #expect(meeting.status == .completed, "\(meeting.errorMessage ?? "")")
        #expect(meeting.sourcePath.hasSuffix("/source.mp3"))
        #expect(meeting.originalPath == nil)
        print("LIVE link: \(meeting.title), \(Int(meeting.durationSeconds)) s, \(MediaRunner.fileSize(URL(filePath: meeting.sourcePath))) bytes")
    }
}
