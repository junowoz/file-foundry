import CryptoKit
import Foundation

/// The two programs behind video downloads: yt-dlp, and Deno, which yt-dlp needs to read YouTube pages.
///
/// They are not shipped inside the app: sites change often and an old yt-dlp stops working within weeks. Both are
/// fetched on first use from their official GitHub releases into Application Support, checked against the published
/// SHA-256, and yt-dlp is refreshed when it gets old or a download fails.
actor DownloadTools {
    static let shared = DownloadTools()

    struct Paths: Sendable {
        var ytDlp: URL
        var deno: URL
    }

    private struct Tool {
        var folder: String
        var archive: URL
        var checksums: URL
        var executable: String
    }

    private static let ytDlp = Tool(
        folder: "yt-dlp",
        archive: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos.zip")!,
        checksums: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!,
        executable: "yt-dlp_macos")
    private static let deno = Tool(
        folder: "deno",
        archive: URL(string: "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip")!,
        checksums: URL(string: "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip.sha256sum")!,
        executable: "deno")

    /// yt-dlp older than this is replaced before the next download.
    static let maxAge: TimeInterval = 3 * 24 * 60 * 60
    /// Newer yt-dlp releases can require a newer Deno.
    static let denoMaxAge: TimeInterval = 30 * 24 * 60 * 60

    private let root: URL
    private var installs: [String: Task<Void, Error>] = [:]
    /// Downloads running right now. Nothing is replaced under a running yt-dlp.
    private var uses = 0

    func beginUse() { uses += 1 }
    func endUse() { uses -= 1 }

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "File Foundry/Tools", directoryHint: .isDirectory)
    }

    /// Both tools, installing what is missing. `progress` is told before anything is fetched.
    func prepare(progress: @Sendable (String) -> Void) async throws -> Paths {
        if !isInstalled(Self.ytDlp) || !isInstalled(Self.deno) {
            progress("Setting up the downloader (first time only)…")
        }
        for (tool, maxAge) in [(Self.deno, Self.denoMaxAge), (Self.ytDlp, Self.maxAge)] {
            if !isInstalled(tool) {
                try await install(tool)
            } else if uses == 0, age(of: tool) > maxAge {
                progress("Updating the downloader…")
                // Offline or GitHub down: the copy already here still works.
                try? await install(tool)
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        return Paths(ytDlp: executable(Self.ytDlp), deno: executable(Self.deno))
    }

    /// Fetches the newest tools after a failed download. Returns false when they are already recent
    /// or another download is using them.
    func updateAfterFailure() async -> Bool {
        // The failed download itself is one use.
        guard uses <= 1, age(of: Self.ytDlp) > 60 * 60 else { return false }
        if age(of: Self.deno) > 24 * 60 * 60 { try? await install(Self.deno) }
        return (try? await install(Self.ytDlp)) != nil
    }

    private func folder(_ tool: Tool) -> URL { root.appending(path: tool.folder, directoryHint: .isDirectory) }
    private func executable(_ tool: Tool) -> URL { folder(tool).appending(path: tool.executable) }
    private func isInstalled(_ tool: Tool) -> Bool { FileManager.default.isExecutableFile(atPath: executable(tool).path) }

    private func age(of tool: Tool) -> TimeInterval {
        let date = (try? folder(tool).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return date.map { Date().timeIntervalSince($0) } ?? .infinity
    }

    /// One install per tool at a time: a second caller waits for the first.
    private func install(_ tool: Tool) async throws {
        let task: Task<Void, Error>
        if let running = installs[tool.folder] {
            task = running
        } else {
            let destination = folder(tool)
            task = Task {
                defer { installs[tool.folder] = nil }
                try await Self.fetch(tool, into: destination)
            }
            installs[tool.folder] = task
        }
        try await Self.value(of: task)
    }

    /// Waits for `task`, but stops waiting as soon as the caller is cancelled. The task itself keeps running.
    static func value(of task: Task<Void, Error>) async throws {
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        Task {
            do { try await task.value; continuation.finish() } catch { continuation.finish(throwing: error) }
        }
        for try await _ in stream {}
        try Task.checkCancellation()
    }

    private static func fetch(_ tool: Tool, into destination: URL) async throws {
        let fm = FileManager.default
        let work = try PrivateTemp.make()
        defer { try? fm.removeItem(at: work) }

        let (sums, sumsResponse) = try await URLSession.shared.data(from: tool.checksums)
        try check(sumsResponse)
        guard let expected = checksum(in: String(decoding: sums, as: UTF8.self), for: tool.archive.lastPathComponent) else {
            throw ToolError.failed("Couldn't verify the downloader. Try again later.")
        }
        let (file, response) = try await URLSession.shared.download(from: tool.archive)
        let archive = work.appending(path: tool.archive.lastPathComponent)
        try fm.moveItem(at: file, to: archive)
        try check(response)
        guard try sha256(of: archive) == expected else {
            throw ToolError.failed("The downloader didn't pass its integrity check, so it wasn't installed. Try again.")
        }

        let unpacked = work.appending(path: "unpacked", directoryHint: .isDirectory)
        let outcome = try await ProcessRunner.run(URL(filePath: "/usr/bin/ditto"), ["-x", "-k", archive.path, unpacked.path])
        guard outcome.succeeded, fm.isExecutableFile(atPath: unpacked.appending(path: tool.executable).path) else {
            throw ToolError.failed("Couldn't unpack the downloader.")
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: unpacked)
        } else {
            try fm.moveItem(at: unpacked, to: destination)
        }
        // The folder date is what `age(of:)` reads.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
    }

    private static func check(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ToolError.failed("Couldn't download the downloader from GitHub. Check your connection and try again.")
        }
    }

    /// Reads "<hash>  <name>" lines (yt-dlp lists every asset; Deno lists one).
    static func checksum(in text: String, for name: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[0].count == 64 else { continue }
            if parts[1].drop(while: { $0 == "*" }) == name[...] { return parts[0].lowercased() }
        }
        return nil
    }

    private static func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
