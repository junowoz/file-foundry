import Darwin
import Foundation

/// `FileFoundry --close-forgotten-servers [--dry-run]`: the daily background run. No UI.
enum DevServersCommand {
    static let flag = "--close-forgotten-servers"

    static func handles(_ arguments: [String]) -> Bool { arguments.contains(flag) }

    /// Runs the cleanup and returns the exit code: 0 on success, 1 when the scan failed.
    static func run(arguments: [String], closer: DevServerCloser? = nil,
                    write: @Sendable (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }) async -> Int32 {
        let dryRun = arguments.contains("--dry-run")
        let closer = closer ?? DevServerCloser.live(history: dryRun ? nil : DevServerHistory())
        do {
            if dryRun {
                for server in try await closer.collect() {
                    write("\(server.status == .automatic ? "would close" : "kept (\(server.status.rawValue))"): \(describe(server))")
                }
            } else {
                for outcome in try await closer.closeAutomatic() {
                    switch outcome.result {
                    case .closed: write("closed: \(describe(outcome.server))")
                    case .couldNotClose(let pids): write("could not close \(pids): \(describe(outcome.server))")
                    case .skipped(let reason): write("skipped (\(reason)): \(describe(outcome.server))")
                    }
                }
            }
            return EXIT_SUCCESS
        } catch {
            write("scan failed, nothing was closed: \(error.localizedDescription)")
            return EXIT_FAILURE
        }
    }

    /// Runs `run` from synchronous code without blocking the work on the main thread.
    static func runBlocking(arguments: [String]) -> Int32 {
        let box = ExitBox()
        Task.detached {
            box.set(await run(arguments: arguments))
        }
        return box.wait()
    }

    static func describe(_ server: ForgottenServer) -> String {
        "pid \(server.rootPid), \(server.name), \(Int(server.age / 3600)) h, ports \(server.ports.map(String.init).joined(separator: ",")), \(server.folder)"
    }
}

private final class ExitBox: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var code: Int32 = EXIT_FAILURE

    func set(_ value: Int32) {
        lock.withLock { code = value }
        semaphore.signal()
    }

    func wait() -> Int32 {
        semaphore.wait()
        return lock.withLock { code }
    }
}
