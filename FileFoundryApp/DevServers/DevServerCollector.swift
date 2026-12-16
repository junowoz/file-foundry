import Darwin
import Foundation

enum DevServerError: LocalizedError {
    case lsofFailed(String)
    case psFailed(String)
    case listFailed

    var errorDescription: String? {
        switch self {
        case .lsofFailed(let reason): "Open connections could not be read. \(reason)"
        case .psFailed(let reason): "The process list could not be read. \(reason)"
        case .listFailed: "The process list could not be read."
        }
    }
}

struct ParsedLsof: Sendable, Equatable {
    var listening: [Int32: Set<Int>] = [:]
    var connections: [DevServerConnection] = []
    var sawProcess = false
}

enum DevServerLsofParser {
    /// Parses `lsof -nP -iTCP -FpnT` output: `p<pid>`, then for each socket `n<name>` and `TST=<state>`.
    static func parse(_ output: String) -> ParsedLsof {
        var parsed = ParsedLsof()
        var pid: Int32?
        var name = ""
        for line in output.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p":
                pid = Int32(value)
                name = ""
                if pid != nil { parsed.sawProcess = true }
            case "n":
                name = value
            case "T":
                guard let pid, value.hasPrefix("ST=") else { continue }
                let state = value.dropFirst(3)
                if state == "LISTEN", let port = port(of: name) {
                    parsed.listening[pid, default: []].insert(port)
                } else if state == "ESTABLISHED", let arrow = name.range(of: "->") {
                    let remote = String(name[arrow.upperBound...])
                    if let colon = remote.lastIndex(of: ":"), let port = Int(remote[remote.index(after: colon)...]) {
                        parsed.connections.append(DevServerConnection(
                            ownerPid: pid, remoteHost: String(remote[..<colon]), remotePort: port))
                    }
                }
            default:
                continue
            }
        }
        return parsed
    }

    /// Port of `*:3000`, `127.0.0.1:3000` or `[::1]:3000`.
    static func port(of name: String) -> Int? {
        let local = name.components(separatedBy: "->").first ?? name
        guard let colon = local.lastIndex(of: ":") else { return nil }
        return Int(local[local.index(after: colon)...])
    }
}

/// Reads processes with libproc and sockets with lsof. Any failure to read sockets is an error, so nothing is closed.
enum DevServerCollector {
    static func collect(uid: UInt32 = getuid()) async throws -> DevServerSnapshot {
        let arguments = try await readArguments()
        let processes = readProcesses(uid: uid, arguments: arguments)
        let lsof = try await readSockets()
        return DevServerSnapshot(processes: processes, listening: lsof.listening, connections: lsof.connections)
    }

    /// The full list of live servers right now.
    static func scan() async throws -> [ForgottenServer] {
        let snapshot = try await collect()
        return DevServerClassifier.classify(snapshot, now: Date(), uid: getuid(), ownPid: getpid())
    }

    static func readSockets() async throws -> ParsedLsof {
        let result: UpdateProcessResult
        do {
            result = try await UpdateProcess.run(
                executable: URL(fileURLWithPath: "/usr/sbin/lsof"), arguments: ["-nP", "-iTCP", "-FpnT"], timeout: 30)
        } catch {
            throw DevServerError.lsofFailed(error.localizedDescription)
        }
        // lsof exits 1 when some file could not be read or nothing matched, which is benign.
        // Judge by the output: it must be parseable and the exit status must not be an error.
        guard result.status == 0 || result.status == 1 else {
            throw DevServerError.lsofFailed("It exited with status \(result.status).")
        }
        let text = String(decoding: result.stdout, as: UTF8.self)
        let parsed = DevServerLsofParser.parse(text)
        if !text.isEmpty, !parsed.sawProcess { throw DevServerError.lsofFailed("Its output was not readable.") }
        return parsed
    }

    static func readArguments() async throws -> [Int32: String] {
        let result: UpdateProcessResult
        do {
            result = try await UpdateProcess.run(
                executable: URL(fileURLWithPath: "/bin/ps"), arguments: ["-ww", "-Ao", "pid=,command="], timeout: 30)
        } catch {
            throw DevServerError.psFailed(error.localizedDescription)
        }
        guard result.status == 0 else { throw DevServerError.psFailed("It exited with status \(result.status).") }
        var out: [Int32: String] = [:]
        for line in String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let trimmed = line.drop(while: { $0 == " " })
            guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { continue }
            out[pid] = String(trimmed[trimmed.index(after: space)...])
        }
        return out
    }

    static func allPids() -> [Int32] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(needed) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    static func startDate(_ info: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    /// Start time of a live process, or nil when it is gone or a zombie.
    static func liveStartTime(_ pid: Int32) -> Date? {
        guard pid > 0, let info = bsdInfo(pid), info.pbi_status != UInt32(SZOMB) else { return nil }
        return startDate(info)
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    static func readProcesses(uid: UInt32, arguments: [Int32: String]) -> [DevServerProcess] {
        var result: [DevServerProcess] = []
        for pid in allPids() {
            guard let info = bsdInfo(pid) else { continue }
            let mine = info.pbi_uid == uid
            let candidate = mine && info.pbi_ppid == 1
            result.append(DevServerProcess(
                pid: pid,
                ppid: Int32(info.pbi_ppid),
                uid: info.pbi_uid,
                startTime: startDate(info),
                path: mine ? executablePath(pid) : nil,
                arguments: arguments[pid] ?? "",
                cwd: candidate ? workingDirectory(pid) : nil))
        }
        return result
    }
}
