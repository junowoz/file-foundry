import Foundation
import Testing
@testable import FileFoundry

@Suite struct DownloaderTests {
    @Test func acceptsLinksAndRejectsOtherText() {
        #expect(MediaDownloader.link(from: " https://youtu.be/abc ")?.host() == "youtu.be")
        #expect(MediaDownloader.link(from: "www.instagram.com/reel/abc/")?.scheme == "https")
        #expect(MediaDownloader.link(from: "hello world") == nil)
        #expect(MediaDownloader.link(from: "file:///etc/hosts") == nil)
        #expect(MediaDownloader.link(from: "--exec") == nil)
    }

    @Test func linkIsAlwaysTheLastArgumentAfterTheSeparator() {
        let url = URL(string: "https://x.com/a/status/1")!
        let arguments = MediaDownloader.arguments(
            url: url, request: .speech, directory: URL(filePath: "/tmp/d"), ffmpegDirectory: URL(filePath: "/tmp/f"),
            deno: URL(filePath: "/tmp/deno"), cookies: .none)
        #expect(Array(arguments.suffix(2)) == ["--", url.absoluteString])
        #expect(arguments.contains("ExtractAudio:-ac 1"))
        #expect(!arguments.contains("--cookies-from-browser"))
    }

    @Test func cancelStopsWaitingForAnInstall() async throws {
        let install = Task<Void, Error> { try await Task.sleep(for: .seconds(30)) }
        defer { install.cancel() }
        let waiter = Task { try await DownloadTools.value(of: install) }
        let started = Date()
        waiter.cancel()
        _ = await waiter.result
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(!install.isCancelled)
    }

    @Test func readsProgressTitleAndChecksum() {
        #expect(MediaDownloader.percent(from: "FFPROG  42.5%") == 0.425)
        #expect(MediaDownloader.percent(from: "[download] 42%") == nil)
        #expect(MediaDownloader.title(of: URL(filePath: "/a/My Video [a1B-_2].mp4")) == "My Video")
        let hash = String(repeating: "a", count: 64)
        #expect(DownloadTools.checksum(in: "\(hash)  yt-dlp_macos\n\(hash.uppercased())  yt-dlp_macos.zip", for: "yt-dlp_macos.zip") == hash)
        #expect(DownloadTools.checksum(in: "\(hash)  other.zip", for: "yt-dlp_macos.zip") == nil)
    }
}

/// Real downloads over the network: FILE_FOUNDRY_LIVE_DOWNLOAD=<link> swift test --filter liveDownload
@Suite struct LiveDownloadTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FILE_FOUNDRY_LIVE_DOWNLOAD"] != nil))
    func liveDownload() async throws {
        let text = try #require(ProcessInfo.processInfo.environment["FILE_FOUNDRY_LIVE_DOWNLOAD"])
        let url = try #require(MediaDownloader.link(from: text))
        for request in [DownloadRequest.speech, .audio(.medium), .video(.p480)] {
            let directory = try PrivateTemp.make()
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = try await MediaDownloader.download(url: url, request: request, into: directory) { _, _ in }
            let info = await MediaProbe.probe(file)
            print("LIVE \(request.label): \(file.lastPathComponent) \(MediaRunner.fileSize(file)) bytes, \(info.kind) video=\(info.videoCodec ?? "-") \(info.height ?? 0)p audio=\(info.audioCodec ?? "-") \(info.duration)s")
            #expect(info.hasAudio)
        }
    }
}
