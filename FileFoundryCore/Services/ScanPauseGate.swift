import Foundation

/// Lets a scan stop between files while paused. `wait()` returns at once when not paused,
/// suspends while paused, and throws `CancellationError` if the task is cancelled meanwhile.
public final class ScanPauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    public init() {}

    public var isPaused: Bool { lock.withLock { paused } }

    public func pause() {
        lock.withLock { paused = true }
    }

    public func resume() {
        let pending: [CheckedContinuation<Void, Error>] = lock.withLock {
            paused = false
            let all = Array(waiters.values)
            waiters.removeAll()
            return all
        }
        pending.forEach { $0.resume() }
    }

    public func wait() async throws {
        try Task.checkCancellation()
        guard isPaused else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let action: () -> Void = lock.withLock {
                    if !paused { return { continuation.resume() } }
                    waiters[id] = continuation
                    return {}
                }
                action()
            }
        } onCancel: {
            let continuation = lock.withLock { waiters.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }
}
