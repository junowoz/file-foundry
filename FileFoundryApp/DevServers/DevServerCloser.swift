import Darwin
import Foundation

/// How the closer looks at and signals processes. Injected so tests never touch real processes.
struct DevServerProcessControl: Sendable {
    /// Start time of a live process, nil when it is gone.
    var startTime: @Sendable (Int32) -> Date?
    var signal: @Sendable (Int32, Int32) -> Void

    static let live = DevServerProcessControl(
        startTime: { DevServerCollector.liveStartTime($0) },
        signal: { pid, sig in _ = kill(pid, sig) })
}

enum DevServerCloseResult: Sendable, Equatable {
    case closed
    case couldNotClose([Int32])
    /// Nothing was signalled: the server is gone or is no longer allowed to be closed.
    case skipped(String)
}

struct DevServerCloseOutcome: Sendable, Equatable {
    var server: ForgottenServer
    var result: DevServerCloseResult
}

enum DevServerCloseTrigger: Sendable {
    case scheduled
    case byHand

    var closedText: String { self == .scheduled ? "Closed (scheduled)" : "Closed (by hand)" }
}

struct DevServerCloser: Sendable {
    var collect: @Sendable () async throws -> [ForgottenServer]
    var control: DevServerProcessControl = .live
    var history: DevServerHistory?
    var termTimeout: TimeInterval = 8
    var killTimeout: TimeInterval = 1
    var pollInterval: TimeInterval = 0.2

    static func live(history: DevServerHistory? = DevServerHistory()) -> DevServerCloser {
        DevServerCloser(collect: { try await DevServerCollector.scan() }, history: history)
    }

    /// The daily cleanup: closes only servers whose fresh status is `.automatic`.
    func closeAutomatic(trigger: DevServerCloseTrigger = .scheduled) async throws -> [DevServerCloseOutcome] {
        let found = try await collect()
        var outcomes: [DevServerCloseOutcome] = []
        for server in found where server.status == .automatic {
            outcomes.append(await close(server, allowed: [.automatic], trigger: trigger))
        }
        return outcomes
    }

    /// Re-collects first and proceeds only when the same root (pid and start time) still has an allowed status.
    func close(_ server: ForgottenServer, allowed: Set<DevServerStatus>,
               trigger: DevServerCloseTrigger = .byHand) async -> DevServerCloseOutcome {
        let current: ForgottenServer
        do {
            let fresh = try await collect()
            guard let match = fresh.first(where: { $0.rootPid == server.rootPid && $0.rootStart == server.rootStart }) else {
                return DevServerCloseOutcome(server: server, result: .skipped("It is no longer running."))
            }
            guard allowed.contains(match.status) else {
                return DevServerCloseOutcome(server: match, result: .skipped(match.status == .inUse ? "It is in use." : "It cannot be closed this way."))
            }
            current = match
        } catch {
            return DevServerCloseOutcome(server: server, result: .skipped(error.localizedDescription))
        }

        let members = current.members.filter { $0.pid > 1 }
        send(SIGTERM, to: members)
        var deadline = Date().addingTimeInterval(termTimeout)
        while !alive(members).isEmpty, Date() < deadline { await pause() }
        let stubborn = alive(members)
        if !stubborn.isEmpty {
            send(SIGKILL, to: stubborn)
            deadline = Date().addingTimeInterval(killTimeout)
            while !alive(stubborn).isEmpty, Date() < deadline { await pause() }
        }
        let left = alive(members).map(\.pid)
        let result: DevServerCloseResult = left.isEmpty ? .closed : .couldNotClose(left)
        let outcome = DevServerCloseOutcome(server: current, result: result)
        history?.record(outcome, trigger: trigger)
        return outcome
    }

    /// A pid is signalled only while it still has the start time seen when the server was found.
    private func send(_ sig: Int32, to members: [DevServerMember]) {
        for member in members where member.pid > 1 && control.startTime(member.pid) == member.start {
            control.signal(member.pid, sig)
        }
    }

    private func alive(_ members: [DevServerMember]) -> [DevServerMember] {
        members.filter { $0.pid > 1 && control.startTime($0.pid) == $0.start }
    }

    private func pause() async {
        try? await Task.sleep(for: .seconds(pollInterval))
    }
}

struct DevServerHistoryEntry: Codable, Sendable, Equatable {
    var date: Date
    var name: String
    var folder: String
    var ports: [Int]
    var outcome: String
}

/// The last 100 closes, kept in Application Support so the background run and the app share it.
struct DevServerHistory: Sendable {
    static let limit = 100
    var url: URL

    init(url: URL = DevServerHistory.defaultURL) { self.url = url }

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/File Foundry/Dev Servers/history.json")
    }

    func load() -> [DevServerHistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([DevServerHistoryEntry].self, from: data)) ?? []
    }

    func record(_ outcome: DevServerCloseOutcome, trigger: DevServerCloseTrigger) {
        let text: String
        switch outcome.result {
        case .closed: text = trigger.closedText
        case .couldNotClose: text = "Could not close"
        case .skipped: return
        }
        append(DevServerHistoryEntry(date: Date(), name: outcome.server.name, folder: outcome.server.folder,
                                     ports: outcome.server.ports, outcome: text))
    }

    func append(_ entry: DevServerHistoryEntry) {
        var entries = load()
        entries.append(entry)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(entries).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Dev Servers history could not be saved: \(error.localizedDescription)\n".utf8))
        }
    }
}
