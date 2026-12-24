import Foundation

enum DownloadFormat: String, CaseIterable, Identifiable, Sendable {
    case mp4, mp3
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
}

enum VideoQuality: Int, CaseIterable, Identifiable, Sendable {
    case best = 0, p1080 = 1080, p720 = 720, p480 = 480, p360 = 360
    var id: Int { rawValue }
    var title: String { self == .best ? "Best" : "\(rawValue)p" }
}

enum AudioQuality: Int, CaseIterable, Identifiable, Sendable {
    case high = 320, medium = 192, low = 128
    var id: Int { rawValue }
    var title: String { "\(rawValue) kbps" }
}

enum DownloadRequest: Equatable, Sendable {
    case video(VideoQuality)
    case audio(AudioQuality)
    /// Small mono MP3 for transcription.
    case speech

    var label: String {
        switch self {
        case .video(let quality): "MP4 · \(quality.title)"
        case .audio(let quality): "MP3 · \(quality.title)"
        case .speech: "MP3"
        }
    }
}

/// Browser whose signed-in session is used for posts that need an account. Off unless the user picks one.
enum CookieBrowser: String, CaseIterable, Identifiable, Sendable {
    case none, chrome, safari, firefox, brave, edge
    static let defaultsKey = "downloads.cookie-browser"
    var id: String { rawValue }
    var title: String { self == .none ? "None" : rawValue.capitalized }
    static var saved: CookieBrowser {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(CookieBrowser.init) ?? .none
    }
}

/// Downloads one video or post with yt-dlp. Arguments are passed as an array, never through a shell.
enum MediaDownloader {
    static let pathMarker = "FFPATH "
    static let progressMarker = "FFPROG "

    /// The pasted text as a web link, or nil. Accepts a link with or without "https://".
    static func link(from text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return url
    }

    static func arguments(url: URL, request: DownloadRequest, directory: URL, ffmpegDirectory: URL, deno: URL,
                          cookies: CookieBrowser) -> [String] {
        var arguments = [
            "--ignore-config", "--no-playlist", "--playlist-items", "1", "--no-mtime",
            "--ffmpeg-location", ffmpegDirectory.path,
            "--js-runtimes", "deno:\(deno.path)",
            "--newline", "--progress", "--progress-template", "download:\(progressMarker)%(progress._percent_str)s",
            "--print", "after_move:\(pathMarker)%(filepath)s",
            "--paths", directory.path, "--output", "%(title).120B [%(id)s].%(ext)s",
        ]
        switch request {
        case .video(let quality):
            // H.264 and AAC first, so the file opens everywhere; the resolution still wins over the codec.
            let size = quality == .best ? "res" : "res:\(quality.rawValue)"
            arguments += ["--format", "bv*+ba/b", "--format-sort", "\(size),vcodec:h264,acodec:aac",
                          "--merge-output-format", "mp4", "--remux-video", "mp4"]
        case .audio(let quality):
            arguments += ["--format", "ba/b", "--extract-audio", "--audio-format", "mp3", "--audio-quality", "\(quality.rawValue)K"]
        case .speech:
            arguments += ["--format", "ba/b", "--extract-audio", "--audio-format", "mp3", "--audio-quality", "64K",
                          "--postprocessor-args", "ExtractAudio:-ac 1"]
        }
        if cookies != .none { arguments += ["--cookies-from-browser", cookies.rawValue] }
        return arguments + ["--", url.absoluteString]
    }

    static func percent(from line: String) -> Double? {
        guard line.hasPrefix(progressMarker) else { return nil }
        let text = line.dropFirst(progressMarker.count).trimmingCharacters(in: .whitespaces).dropLast()
        return Double(text).map { min(max($0 / 100, 0), 1) }
    }

    /// A short, plain reason from yt-dlp's error output.
    static func message(fromError text: String) -> String {
        let lower = text.lowercased()
        if ["login required", "log in", "sign in", "cookies", "rate-limit", "private"].contains(where: lower.contains) {
            return "This post needs a signed-in account. Choose your browser in Download Options and try again."
        }
        if lower.contains("unsupported url") { return "This link isn't a video that can be downloaded." }
        if lower.contains("no video") { return "There's no video in this post." }
        let line = text.split(whereSeparator: \.isNewline).last { $0.hasPrefix("ERROR:") }
        return line.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) } ?? "The download failed. Try again."
    }

    /// The video title, without the " [id]" added to keep file names apart.
    static func title(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        let trimmed = name.replacingOccurrences(of: #" \[[^\[\]]*\]$"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? name : trimmed
    }

    /// Downloads into `directory`, which should be empty and private, and returns the finished file.
    /// `progress` gets a status line and, while bytes are arriving, a fraction.
    static func download(
        url: URL, request: DownloadRequest, into directory: URL,
        progress: @escaping @Sendable (String, Double?) -> Void
    ) async throws -> URL {
        guard let ffmpeg = ToolLocator.locate("ffmpeg") else { throw ToolError.toolMissing("FFmpeg") }
        let tools = try await DownloadTools.shared.prepare { progress($0, nil) }
        await DownloadTools.shared.beginUse()
        defer { Task { await DownloadTools.shared.endUse() } }
        let file: URL
        do {
            file = try await run(tools: tools, ffmpeg: ffmpeg, url: url, request: request, into: directory, progress: progress)
        } catch let error as ToolError {
            // Sites change often: a newer yt-dlp is the usual fix.
            guard await DownloadTools.shared.updateAfterFailure() else { throw error }
            file = try await run(tools: tools, ffmpeg: ffmpeg, url: url, request: request, into: directory, progress: progress)
        }
        guard case .video = request else { return file }
        do {
            return try await playableEverywhere(file, progress: progress)
        } catch where !Task.isCancelled && !(error is CancellationError) {
            // The downloaded video is still good: keep it rather than lose it to a failed conversion.
            return file
        }
    }

    /// Instagram often has only VP9, which QuickTime, Photos and iPhones don't play: convert it to H.264 with the
    /// Convert tool. Above 1080p the original is kept, because converting it takes very long.
    private static func playableEverywhere(_ file: URL, progress: @escaping @Sendable (String, Double?) -> Void) async throws -> URL {
        let info = await MediaProbe.probe(file)
        guard info.videoCodec == "vp9", min(info.width ?? 0, info.height ?? 0) <= 1080 else { return file }
        progress("Converting to H.264…", nil)
        let temp = try PrivateTemp.make()
        let folder = file.deletingLastPathComponent().appending(path: "h264", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: file.lastPathComponent)
        let plan = ConversionPlanner.make(preset: .videoH264, info: info, input: file,
                                          output: MediaRunner.stagedURL(tempDir: temp, ext: "mp4"))
        let result = try await MediaRunner.run(
            plan: plan, originalBytes: MediaRunner.fileSize(file), input: file, output: output, tempDir: temp,
            handle: ProcessHandle()
        ) { progress("Converting to H.264…", $0.fraction) }
        return result.outputURL
    }

    private static func run(
        tools: DownloadTools.Paths, ffmpeg: URL, url: URL, request: DownloadRequest, into directory: URL,
        progress: @escaping @Sendable (String, Double?) -> Void
    ) async throws -> URL {
        progress("Reading the link…", nil)
        let paths = LineTail(limit: 1)
        let arguments = arguments(url: url, request: request, directory: directory,
                                  ffmpegDirectory: ffmpeg.deletingLastPathComponent(), deno: tools.deno, cookies: .saved)
        let outcome = try await ProcessRunner.run(tools.ytDlp, arguments) { line in
            if let fraction = percent(from: line) {
                progress(fraction < 1 ? "Downloading…" : "Converting…", fraction < 1 ? fraction : nil)
            } else if line.hasPrefix(pathMarker) {
                paths.append(String(line.dropFirst(pathMarker.count)))
            }
        }
        if outcome.cancelled || Task.isCancelled { throw CancellationError() }
        guard outcome.succeeded else { throw ToolError.failed(message(fromError: outcome.stderrTail)) }
        let file = URL(filePath: paths.text)
        guard !paths.text.isEmpty, FileManager.default.fileExists(atPath: file.path) else {
            throw ToolError.failed("Nothing was downloaded from this link.")
        }
        return file
    }
}
