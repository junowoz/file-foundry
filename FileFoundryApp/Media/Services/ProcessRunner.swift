import Foundation

/// Thread-safe handle used to cancel a running child process.
final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Returns false when cancel() already happened; the caller must terminate the process.
    func attach(_ process: Process) -> Bool {
        lock.withLock {
            if cancelled { return false }
            self.process = process
            return true
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning {
                // yt-dlp starts its own ffmpeg, which would outlive it and keep the output pipes open.
                ProcessHandle.terminateChildren(of: process.processIdentifier)
                process.terminate()
            }
        }
    }

    static func terminateChildren(of parent: pid_t) {
        var children = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
        for child in children.prefix(max(0, Int(count))) where child > 0 {
            terminateChildren(of: child)
            kill(child, SIGTERM)
        }
    }
}

final class LineTail: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func append(_ line: String) {
        lock.withLock {
            lines.append(line)
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
        }
    }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

struct ProcessOutcome: Sendable {
    var status: Int32
    var cancelled: Bool
    var stderrTail: String
    var succeeded: Bool { status == 0 && !cancelled }
}

enum ToolError: LocalizedError {
    case toolMissing(String)
    case failed(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .toolMissing(let name): "\(name) is missing from this copy of File Foundry. Download the app again from its GitHub release."
        case .failed(let message), .invalid(let message): message
        }
    }
}

/// Runs an executable directly (never through a shell). Arguments are passed as an array.
enum ProcessRunner {
    private static let registry = ProcessRegistry()

    /// Stops every child process still running: SIGTERM, then SIGKILL after a short wait (about 1 s in total).
    /// Synchronous and safe to call while the app quits.
    static func terminateAll() {
        registry.terminateAll()
    }

    static func run(
        _ executable: URL,
        _ arguments: [String],
        handle: ProcessHandle = ProcessHandle(),
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessOutcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let outHandle = out.fileHandleForReading
        let errHandle = err.fileHandleForReading
        let tail = LineTail(limit: 14)

        // Both pipes are drained at the same time, each on a thread of its own, so a chatty child can never fill a pipe
        // buffer and stall. `FileHandle.bytes` can't do this: its blocking reads take turns, so a silent stderr held
        // back stdout until yt-dlp filled it and stopped for good.
        let readers = DispatchGroup()
        read(outHandle, in: readers) { onStdoutLine?($0) }
        read(errHandle, in: readers) { tail.append($0) }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { finished in
                    registry.remove(finished)
                    continuation.resume(returning: finished.terminationStatus)
                }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    // Nothing will write, so closing our ends lets both readers finish.
                    try? out.fileHandleForWriting.close()
                    try? err.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                    return
                }
                registry.add(process)
                if !handle.attach(process) { process.terminate() }
            }
        } onCancel: {
            handle.cancel()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            readers.notify(queue: .global()) { continuation.resume() }
        }
        return ProcessOutcome(status: status, cancelled: handle.isCancelled, stderrTail: tail.text)
    }

    /// Reads `handle` to its end and reports every non-empty line, split at "\n" or "\r".
    private static func read(_ handle: FileHandle, in group: DispatchGroup, onLine: @escaping @Sendable (String) -> Void) {
        group.enter()
        Thread.detachNewThread {
            defer { group.leave() }
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                var lines = pending.split(omittingEmptySubsequences: false) { $0 == 0x0A || $0 == 0x0D }
                pending = Data(lines.removeLast())
                for line in lines where !line.isEmpty { onLine(String(decoding: line, as: UTF8.self)) }
            }
            if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
        }
    }
}

/// Thread-safe set of running child processes.
private final class ProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func add(_ process: Process) {
        lock.withLock { processes[ObjectIdentifier(process)] = process }
    }

    func remove(_ process: Process) {
        lock.withLock { _ = processes.removeValue(forKey: ObjectIdentifier(process)) }
    }

    func terminateAll() {
        let running = lock.withLock { Array(processes.values) }.filter(\.isRunning)
        guard !running.isEmpty else { return }
        for process in running {
            ProcessHandle.terminateChildren(of: process.processIdentifier)
            process.terminate()
        }
        if !Self.waitUntilStopped(running, seconds: 0.6) {
            for process in running where process.isRunning { kill(process.processIdentifier, SIGKILL) }
            _ = Self.waitUntilStopped(running, seconds: 0.3)
        }
    }

    private static func waitUntilStopped(_ processes: [Process], seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while processes.contains(where: \.isRunning) {
            if Date() >= deadline { return false }
            usleep(20_000)
        }
        return true
    }
}

enum FFmpegProgress {
    /// Parses `out_time_us=` / `out_time_ms=` lines (both are microseconds in ffmpeg) into seconds.
    static func seconds(from line: String) -> Double? {
        for key in ["out_time_us=", "out_time_ms="] where line.hasPrefix(key) {
            guard let value = Double(line.dropFirst(key.count)), value >= 0 else { return nil }
            return value / 1_000_000
        }
        return nil
    }

    static func fraction(from line: String, duration: Double?) -> Double? {
        guard let duration, duration > 0, let seconds = seconds(from: line) else { return nil }
        return min(max(seconds / duration, 0), 1)
    }
}

enum FFmpegRunner {
    static let baseArguments = ["-hide_banner", "-loglevel", "error", "-progress", "pipe:1", "-nostats"]

    /// Input options for an ffmpeg/ffprobe input: local files and pipes only (no network, no `concat:`/`subfile:` hops),
    /// and an absolute path so a name like `a:b.mov` is never parsed as a protocol. `-i` stays right before the path.
    static func inputArguments(_ url: URL) -> [String] {
        ["-protocol_whitelist", "file,pipe", "-i", absolutePath(url)]
    }

    static func absolutePath(_ url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.path
    }

    /// Runs ffmpeg with progress reporting. `arguments` should start with `baseArguments`.
    static func run(
        arguments: [String],
        duration: Double?,
        handle: ProcessHandle,
        onFraction: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let ffmpeg = ToolLocator.locate("ffmpeg") else { throw ToolError.toolMissing("FFmpeg") }
        let outcome = try await ProcessRunner.run(ffmpeg, arguments, handle: handle) { line in
            if let fraction = FFmpegProgress.fraction(from: line, duration: duration) { onFraction(fraction) }
        }
        if outcome.cancelled { throw CancellationError() }
        guard outcome.succeeded else {
            let detail = outcome.stderrTail.isEmpty ? "FFmpeg exited with code \(outcome.status)." : outcome.stderrTail
            throw ToolError.failed(detail)
        }
    }
}
