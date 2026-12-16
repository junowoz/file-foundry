import Foundation

/// A process as the collector saw it. `path` and `cwd` are nil when the lookup failed,
/// and a process with a missing fact never qualifies as a server root.
struct DevServerProcess: Sendable, Equatable {
    var pid: Int32
    var ppid: Int32
    var uid: UInt32
    var startTime: Date
    var path: String?
    var arguments: String
    var cwd: String?
}

/// An established TCP connection: who owns this end and where the other end is.
struct DevServerConnection: Sendable, Equatable {
    var ownerPid: Int32
    var remoteHost: String
    var remotePort: Int
}

struct DevServerSnapshot: Sendable, Equatable {
    var processes: [DevServerProcess]
    var listening: [Int32: Set<Int>]
    var connections: [DevServerConnection]
}

/// One member of a server's process tree. The start time tells a pid apart from a later reuse of it.
struct DevServerMember: Sendable, Equatable, Hashable {
    var pid: Int32
    var start: Date
}

enum DevServerStatus: String, Sendable, Codable {
    /// Something outside the tree is connected to one of its ports.
    case inUse
    /// Started by Claude Code: the daily cleanup may close it.
    case automatic
    /// Runs from the person's own folder: shown and closable by hand, never closed by the cleanup.
    case manual
}

struct ForgottenServer: Sendable, Equatable, Identifiable {
    var rootPid: Int32
    var rootStart: Date
    /// Root first, then its descendants.
    var members: [DevServerMember]
    var name: String
    var folder: String
    var ports: [Int]
    var age: TimeInterval
    var status: DevServerStatus
    /// True when it was started by Claude Code, whatever its status is right now.
    var startedByClaude: Bool

    var id: String { "\(rootPid)-\(rootStart.timeIntervalSince1970)" }
}

enum DevServerClassifier {
    static let minimumAge: TimeInterval = 24 * 3600
    static let runtimeNames: Set<String> = [
        "node", "npm", "npx", "pnpm", "yarn", "bun", "deno", "workerd", "esbuild", "pocketbase", "ruby", "php",
    ]
    static let loopbackHosts: Set<String> = ["127.0.0.1", "[::1]", "::1"]

    static func isRuntime(_ executable: String) -> Bool {
        let name = executable.lowercased()
        if runtimeNames.contains(name) { return true }
        // python, python3, python3.12 (not "pythonista")
        guard name.hasPrefix("python") else { return false }
        return name.dropFirst("python".count).allSatisfy { $0.isNumber || $0 == "." }
    }

    /// Folder that marks a server as started by Claude Code for this user.
    static func claudeMarkers(uid: UInt32) -> [String] {
        ["/private/tmp/claude-\(uid)/", "/.claude/worktrees/"]
    }

    static func classify(_ snapshot: DevServerSnapshot, now: Date, uid: UInt32, ownPid: Int32) -> [ForgottenServer] {
        var byPid: [Int32: DevServerProcess] = [:]
        var children: [Int32: [Int32]] = [:]
        for process in snapshot.processes {
            byPid[process.pid] = process
            children[process.ppid, default: []].append(process.pid)
        }
        // The app itself and every process above it are never candidates.
        var protectedPids: Set<Int32> = [ownPid]
        var cursor = ownPid
        while let parent = byPid[cursor]?.ppid, parent > 0, protectedPids.insert(parent).inserted { cursor = parent }

        var result: [ForgottenServer] = []
        for root in snapshot.processes.sorted(by: { $0.pid < $1.pid }) {
            guard root.pid > 1, root.ppid == 1, root.uid == uid, !protectedPids.contains(root.pid) else { continue }
            guard now.timeIntervalSince(root.startTime) >= minimumAge else { continue }
            guard let path = root.path, let cwd = root.cwd, !path.isEmpty, !cwd.isEmpty else { continue }
            let executable = (path as NSString).lastPathComponent
            guard isRuntime(executable) else { continue }

            var members: [DevServerProcess] = []
            var seen: Set<Int32> = [root.pid]
            var queue = [root.pid]
            while !queue.isEmpty {
                let pid = queue.removeFirst()
                if let process = byPid[pid] { members.append(process) }
                for child in children[pid] ?? [] where child > 1 && seen.insert(child).inserted {
                    if let process = byPid[child], process.uid == uid { queue.append(child) }
                }
            }
            let memberPids = Set(members.map(\.pid))
            guard memberPids.isDisjoint(with: protectedPids) else { continue }
            var ports: Set<Int> = []
            for pid in memberPids { ports.formUnion(snapshot.listening[pid] ?? []) }
            guard !ports.isEmpty else { continue }

            let inUse = snapshot.connections.contains {
                !memberPids.contains($0.ownerPid) && loopbackHosts.contains($0.remoteHost) && ports.contains($0.remotePort)
            }
            let startedByClaude = isClaudeFolder(cwd: cwd, arguments: root.arguments, uid: uid)
            let status: DevServerStatus = inUse ? .inUse : (startedByClaude ? .automatic : .manual)
            result.append(ForgottenServer(
                rootPid: root.pid,
                rootStart: root.startTime,
                members: members.map { DevServerMember(pid: $0.pid, start: $0.startTime) },
                name: displayName(executable: executable, arguments: root.arguments),
                folder: cwd,
                ports: ports.sorted(),
                age: now.timeIntervalSince(root.startTime),
                status: status,
                startedByClaude: startedByClaude))
        }
        return result
    }

    /// The folder is compared with a trailing slash, so a cwd equal to the folder itself also matches.
    static func isClaudeFolder(cwd: String, arguments: String, uid: UInt32) -> Bool {
        let folder = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return claudeMarkers(uid: uid).contains { folder.contains($0) || arguments.contains($0) }
    }

    /// Launchers that say nothing about what is running: "pnpm exec wrangler dev" is wrangler.
    private static let launcherWords: Set<String> = ["npm", "npx", "pnpm", "yarn", "bun", "exec", "run", "dlx"]

    /// "node", or "node · vite" when the command names a script or tool.
    static func displayName(executable: String, arguments: String) -> String {
        let tokens = arguments.split(separator: " ", omittingEmptySubsequences: true).dropFirst()
        for token in tokens where !token.hasPrefix("-") {
            let base = (String(token) as NSString).lastPathComponent
            if launcherWords.contains(base.lowercased()) { continue }
            if !base.isEmpty, base.lowercased() != executable.lowercased() { return "\(executable) · \(base)" }
            break
        }
        return executable
    }
}
