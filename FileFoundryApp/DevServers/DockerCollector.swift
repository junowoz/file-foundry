import Darwin
import Foundation

// MARK: - Model

struct DockerContainer: Sendable, Equatable {
    var id: String
    var name: String
    var image: String
    var state: String
    /// "Stopped 12 hours ago", "Never started" or "Dead".
    var detail: String
}

struct DockerVolume: Sendable, Equatable {
    var name: String
    var bytes: Int64?

    /// Anonymous volumes are named by a 64-character hexadecimal ID.
    var isAnonymous: Bool { DockerCollector.isAnonymousVolume(name) }
    var displayName: String { isAnonymous ? String(name.prefix(12)) : name }
}

struct DockerImage: Sendable, Equatable {
    var imageID: String
    /// `repository:tag`, nil for an untagged image.
    var reference: String?
    var bytes: Int64?

    var displayName: String { reference ?? DockerCollector.shortID(imageID) }
    /// An image with several tags is removed by the one tag shown, so the other tags stay.
    var removeTarget: String { reference ?? imageID }
}

struct DockerBuildCache: Sendable, Equatable {
    var bytes: Int64
    var records: Int
}

/// One thing the user can delete.
enum DockerItem: Sendable, Equatable, Identifiable {
    case container(DockerContainer)
    case volume(DockerVolume)
    case image(DockerImage)
    case cache(DockerBuildCache)

    var id: String {
        switch self {
        case .container(let c): "container:\(c.id)"
        case .volume(let v): "volume:\(v.name)"
        case .image(let i): "image:\(i.imageID)|\(i.reference ?? "")"
        case .cache: "cache"
        }
    }

    var name: String {
        switch self {
        case .container(let c): c.name
        case .volume(let v): v.displayName
        case .image(let i): i.displayName
        case .cache: "Build cache"
        }
    }

    var bytes: Int64 {
        switch self {
        case .container: 0
        case .volume(let v): v.bytes ?? 0
        case .image(let i): i.bytes ?? 0
        case .cache(let c): c.bytes
        }
    }
}

struct DockerInventory: Sendable, Equatable {
    var containers: [DockerContainer] = []
    var volumes: [DockerVolume] = []
    var images: [DockerImage] = []
    var cache: DockerBuildCache?

    var isEmpty: Bool { containers.isEmpty && volumes.isEmpty && images.isEmpty && cache == nil }

    /// Space that deleting everything listed would free, at most. Images with several tags count once.
    var reclaimableBytes: Int64 {
        var seen = Set<String>()
        let imageBytes = images.reduce(Int64(0)) { sum, image in
            seen.insert(image.imageID).inserted ? sum + (image.bytes ?? 0) : sum
        }
        return volumes.reduce(0) { $0 + ($1.bytes ?? 0) } + imageBytes + (cache?.bytes ?? 0)
    }
}

/// What a scan found. A Docker problem never affects the server list, and the reverse.
enum DockerScanResult: Sendable, Equatable {
    /// Not installed, or it uses a remote host: no Docker section at all.
    case absent
    /// Installed, but the engine is not running. It is never started from here.
    case notRunning
    case inventory(DockerInventory)
    case failed(String)
}

enum DockerAvailability: Sendable, Equatable {
    case notInstalled
    case notRunning
    /// The active context points at a remote host. Nothing there is touched.
    case remote(String)
    case ready(cli: String, socket: String)
}

enum DockerError: LocalizedError {
    case timedOut
    case launchFailed(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .timedOut: "Docker took too long to answer."
        case .launchFailed(let reason): "Docker could not be started. \(reason)"
        case .unreadable(let reason): "Docker's answer could not be read. \(reason)"
        }
    }
}

// MARK: - Probe and runner (injected in tests)

struct DockerProbe: Sendable {
    var home: String
    var isExecutable: @Sendable (String) -> Bool
    var readFile: @Sendable (String) -> Data?
    var listDirectory: @Sendable (String) -> [String]
    var runningExecutables: @Sendable () -> [String]
    var socketAccepts: @Sendable (String) -> Bool

    static let live = DockerProbe(
        home: NSHomeDirectory(),
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        readFile: { FileManager.default.contents(atPath: $0) },
        listDirectory: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
        runningExecutables: { DockerCollector.liveExecutablePaths() },
        socketAccepts: { DockerCollector.socketAccepts($0) })
}

struct DockerCommandResult: Sendable, Equatable {
    var status: Int32
    var stdout: String
    var stderr: String
}

/// Runs the Docker CLI with an argument array, never through a shell.
struct DockerRunner: Sendable {
    var run: @Sendable (_ executable: String, _ arguments: [String], _ timeout: TimeInterval) async throws -> DockerCommandResult

    static let live = DockerRunner { executable, arguments, timeout in
        try await DockerProcessRun.execute(executable: executable, arguments: arguments, timeout: timeout)
    }
}

// MARK: - Collector

/// Finds Docker things nobody is using. Read-only, and it never starts Docker or OrbStack.
enum DockerCollector {
    static let scanTimeout: TimeInterval = 30

    static func candidatePaths(home: String) -> [String] {
        ["/usr/local/bin", "/opt/homebrew/bin", "\(home)/.orbstack/bin", "\(home)/.docker/bin",
         "/Applications/OrbStack.app/Contents/MacOS/xbin", "/Applications/Docker.app/Contents/Resources/bin"]
            .map { $0 + "/docker" }
    }

    /// The engine must already be running: its process is alive and the active context's socket accepts a connection.
    static func locate(_ probe: DockerProbe = .live) -> DockerAvailability {
        guard let cli = candidatePaths(home: probe.home).first(where: probe.isExecutable) else { return .notInstalled }
        switch endpoint(probe) {
        case .remote(let description):
            return .remote(description)
        case .unix(let socket):
            guard engineProcessRunning(probe.runningExecutables()),
                  socket.utf8.count < 104,
                  probe.socketAccepts(socket) else { return .notRunning }
            return .ready(cli: cli, socket: socket)
        }
    }

    enum Endpoint: Equatable { case unix(String), remote(String) }

    /// The active context's endpoint, read from Docker's own files without running the CLI.
    static func endpoint(_ probe: DockerProbe) -> Endpoint {
        let dockerDir = probe.home + "/.docker"
        var name = "default"
        if let data = probe.readFile(dockerDir + "/config.json"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let current = json["currentContext"] as? String, !current.isEmpty {
            name = current
        }
        if name == "default" { return .unix("/var/run/docker.sock") }
        let metaDir = dockerDir + "/contexts/meta"
        for entry in probe.listDirectory(metaDir) {
            guard let data = probe.readFile("\(metaDir)/\(entry)/meta.json"),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["Name"] as? String == name,
                  let endpoints = json["Endpoints"] as? [String: Any],
                  let docker = endpoints["docker"] as? [String: Any],
                  let host = docker["Host"] as? String else { continue }
            return host.hasPrefix("unix://") && host.count > 7 ? .unix(String(host.dropFirst(7))) : .remote(host)
        }
        return .remote("context \(name)")
    }

    static func engineProcessRunning(_ paths: [String]) -> Bool {
        paths.contains { path in
            let last = (path as NSString).lastPathComponent.lowercased()
            return path.contains("/OrbStack.app/Contents/") || path.contains("com.docker.backend")
                || path.contains("/Docker.app/Contents/MacOS/")
                || ["colima", "limactl", "dockerd", "com.docker.backend"].contains(last)
                || path.contains("/Rancher Desktop.app/Contents/")
        }
    }

    static func scan(probe: DockerProbe = .live, runner: DockerRunner = .live) async -> DockerScanResult {
        switch locate(probe) {
        case .notInstalled, .remote: return .absent
        case .notRunning: return .notRunning
        case .ready(let cli, let socket):
            do {
                async let ps = runner.run(cli, hostArguments(socket) + ["ps", "-a", "--no-trunc", "--format", "{{json .}}"], scanTimeout)
                async let df = runner.run(cli, hostArguments(socket) + ["system", "df", "-v", "--format", "json"], scanTimeout)
                let (psResult, dfResult) = try await (ps, df)
                guard psResult.status == 0 else { return .failed(failureReason("The container list", psResult)) }
                guard dfResult.status == 0 else { return .failed(failureReason("The disk usage", dfResult)) }
                return .inventory(try inventory(ps: psResult.stdout, df: dfResult.stdout))
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// The checked socket is passed to every command, so the CLI can never pick another host.
    static func hostArguments(_ socket: String) -> [String] { ["-H", "unix://" + socket] }

    static func failureReason(_ what: String, _ result: DockerCommandResult) -> String {
        "\(what) could not be read. \(shortReason(result.stderr))"
    }

    /// One short line from Docker's error text.
    static func shortReason(_ stderr: String) -> String {
        let line = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? "It exited with an error."
        var text = line
        for prefix in ["Error response from daemon: ", "Error: ", "error: "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        if text.count > 140 { text = String(text.prefix(137)) + "…" }
        return text.hasSuffix(".") ? text : text + "."
    }

    // MARK: Parsing

    private struct PsRow {
        var id: String, name: String, image: String, state: String, status: String, mounts: [String]
    }

    static func inventory(ps: String, df: String) throws -> DockerInventory {
        var rows: [PsRow] = []
        for line in ps.split(whereSeparator: \.isNewline) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["ID"] as? String else { throw DockerError.unreadable("The container list was not valid.") }
            rows.append(PsRow(
                id: id,
                name: ((object["Names"] as? String) ?? id).split(separator: ",").first.map(String.init) ?? id,
                image: object["Image"] as? String ?? "",
                state: (object["State"] as? String ?? "").lowercased(),
                status: object["Status"] as? String ?? "",
                mounts: (object["Mounts"] as? String ?? "").split(separator: ",").map(String.init)))
        }
        guard let data = df.data(using: .utf8),
              let usage = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DockerError.unreadable("The disk usage was not valid.")
        }

        var result = DockerInventory()
        result.containers = rows.filter { ["exited", "created", "dead"].contains($0.state) }.map {
            DockerContainer(id: $0.id, name: $0.name, image: $0.image, state: $0.state, detail: stoppedText(state: $0.state, status: $0.status))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // A volume is unused only when Docker counts no container on it and no container, running or stopped, mounts it.
        let mounted = Set(rows.flatMap(\.mounts))
        for volume in usage["Volumes"] as? [[String: Any]] ?? [] {
            guard let name = volume["Name"] as? String, (volume["Links"] as? String) == "0", !mounted.contains(name) else { continue }
            result.volumes.append(DockerVolume(name: name, bytes: parseBytes(volume["Size"] as? String ?? "")))
        }
        result.volumes.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) }

        // An image is unused when no container, running or stopped, was made from it.
        let usedNames = Set(rows.map(\.image))
        for image in usage["Images"] as? [[String: Any]] ?? [] {
            guard let id = image["ID"] as? String, (image["Containers"] as? String) == "0" else { continue }
            let repository = image["Repository"] as? String ?? ""
            let tag = image["Tag"] as? String ?? ""
            let reference = repository.isEmpty || repository == "<none>" || tag.isEmpty || tag == "<none>" ? nil : "\(repository):\(tag)"
            let short = shortID(id)
            if usedNames.contains(where: { $0 == reference || $0 == id || $0 == short || (reference == nil && $0.hasPrefix(short)) }) { continue }
            let size = parseBytes(image["UniqueSize"] as? String ?? "") ?? parseBytes(image["Size"] as? String ?? "")
            result.images.append(DockerImage(imageID: id, reference: reference, bytes: size))
        }
        result.images.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) }

        var seen = Set<String>()
        var cacheBytes: Int64 = 0
        for record in usage["BuildCache"] as? [[String: Any]] ?? [] {
            guard let id = record["ID"] as? String, (record["InUse"] as? String)?.lowercased() == "false", seen.insert(id).inserted else { continue }
            cacheBytes += parseBytes(record["Size"] as? String ?? "") ?? 0
        }
        if !seen.isEmpty { result.cache = DockerBuildCache(bytes: cacheBytes, records: seen.count) }
        return result
    }

    static func stoppedText(state: String, status: String) -> String {
        switch state {
        case "created": return "Never started"
        case "dead": return "Dead"
        default:
            if let close = status.firstIndex(of: ")") {
                let rest = status[status.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return "Stopped \(rest)" }
            }
            return "Stopped"
        }
    }

    static func isAnonymousVolume(_ name: String) -> Bool {
        name.count == 64 && name.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func shortID(_ id: String) -> String {
        String((id.hasPrefix("sha256:") ? String(id.dropFirst(7)) : id).prefix(12))
    }

    /// Docker prints decimal sizes such as `23.05MB`, `121kB` or `1.623GB`.
    static func parseBytes(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let units: [(String, Double)] = [("tib", 1_099_511_627_776), ("gib", 1_073_741_824), ("mib", 1_048_576), ("kib", 1024),
                                         ("tb", 1e12), ("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("b", 1)]
        let lower = trimmed.lowercased()
        guard let (suffix, factor) = units.first(where: { lower.hasSuffix($0.0) }),
              let number = Double(lower.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)), number >= 0 else { return nil }
        return Int64((number * factor).rounded())
    }

    // MARK: Live probes

    static func liveExecutablePaths() -> [String] {
        DevServerCollector.allPids().compactMap { DevServerCollector.executablePath($0) }
    }

    /// Connects and closes at once. A socket nobody listens on refuses immediately, so this cannot wake an engine.
    static func socketAccepts(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in path.utf8.enumerated() { raw[index] = byte }
            raw[path.utf8.count] = 0
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, 2000) > 0 else { return false }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size)
        return error == 0
    }
}

// MARK: - Human sizes

enum DockerFormat {
    /// Decimal units, like Docker and Finder: `23.1 MB`.
    static func size(_ bytes: Int64) -> String {
        let units = ["B", "kB", "MB", "GB", "TB"]
        var value = Double(max(bytes, 0))
        var index = 0
        while value >= 1000, index < units.count - 1 { value /= 1000; index += 1 }
        if index == 0 { return "\(Int64(value)) B" }
        let text = String(format: "%.1f", value)
        return "\(text.hasSuffix(".0") ? String(text.dropLast(2)) : text) \(units[index])"
    }

    static func size(_ bytes: Int64?) -> String { bytes.map(size) ?? "Unknown size" }
}

// MARK: - Process

/// Runs the CLI with both pipes drained as it goes, so large output cannot fill a pipe and block it.
private final class DockerProcessRun: @unchecked Sendable {
    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var timedOut = false

    static func execute(executable: String, arguments: [String], timeout: TimeInterval) async throws -> DockerCommandResult {
        try Task.checkCancellation()
        let run = DockerProcessRun(executable: executable, arguments: arguments)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.start(timeout: timeout) { continuation.resume(with: $0) }
            }
        } onCancel: {
            run.stop()
        }
    }

    private init(executable: String, arguments: [String]) {
        let directory = (executable as NSString).deletingLastPathComponent
        // A clean environment: no DOCKER_HOST or DOCKER_CONTEXT can redirect the CLI, and the default builder follows the checked socket.
        let environment = [
            "HOME": NSHomeDirectory(),
            "PATH": "\(directory):/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin",
            "DOCKER_CLI_HINTS": "false",
            "BUILDX_BUILDER": "default",
            "LANG": "en_US.UTF-8"
        ]
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    private func start(timeout: TimeInterval, completion: @escaping @Sendable (Result<DockerCommandResult, Error>) -> Void) {
        attach(outPipe) { [self] data in lock.withLock { out.append(data) } }
        attach(errPipe) { [self] data in lock.withLock { err.append(data) } }
        process.terminationHandler = { [self] _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let restOut = outPipe.fileHandleForReading.readDataToEndOfFile()
            let restErr = errPipe.fileHandleForReading.readDataToEndOfFile()
            let (stdout, stderr, expired) = lock.withLock { () -> (Data, Data, Bool) in
                out.append(restOut)
                err.append(restErr)
                return (out, err, timedOut)
            }
            if expired {
                completion(.failure(DockerError.timedOut))
            } else {
                completion(.success(DockerCommandResult(status: process.terminationStatus,
                                                        stdout: String(decoding: stdout, as: UTF8.self),
                                                        stderr: String(decoding: stderr, as: UTF8.self))))
            }
        }
        do {
            try process.run()
        } catch {
            completion(.failure(DockerError.launchFailed(error.localizedDescription)))
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
            guard process.isRunning else { return }
            lock.withLock { timedOut = true }
            stop()
        }
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    private func attach(_ pipe: Pipe, append: @escaping @Sendable (Data) -> Void) {
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { append(data) }
        }
    }
}
