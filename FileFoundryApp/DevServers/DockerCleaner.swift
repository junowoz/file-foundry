import Foundation

enum DockerRemovalResult: Sendable, Equatable {
    case removed
    /// Nothing was removed: the item is gone, in use again, or could not be checked.
    case skipped(String)
    case failed(String)
}

struct DockerRemovalOutcome: Sendable, Equatable {
    var item: DockerItem
    var result: DockerRemovalResult
}

/// Removes the Docker items the user picked, one at a time. It only removes what Docker itself allows without force.
struct DockerCleaner: Sendable {
    var probe: DockerProbe = .live
    var runner: DockerRunner = .live

    static let removeTimeout: TimeInterval = 120
    static let pruneTimeout: TimeInterval = 600

    func remove(_ items: [DockerItem]) async -> [DockerRemovalOutcome] {
        guard !items.isEmpty else { return [] }
        guard case .ready(let cli, let socket) = DockerCollector.locate(probe) else {
            return items.map { DockerRemovalOutcome(item: $0, result: .skipped("Docker is not running.")) }
        }
        var outcomes: [DockerRemovalOutcome] = []
        for item in items {
            outcomes.append(DockerRemovalOutcome(item: item, result: await remove(item, cli: cli, socket: socket)))
        }
        return outcomes
    }

    private func remove(_ item: DockerItem, cli: String, socket: String) async -> DockerRemovalResult {
        let host = DockerCollector.hostArguments(socket)
        do {
            if let reason = try await recheck(item, cli: cli, host: host) { return .skipped(reason) }
            guard let arguments = Self.removeArguments(item) else { return .skipped("Its name cannot be used safely.") }
            let timeout: TimeInterval = if case .cache = item { Self.pruneTimeout } else { Self.removeTimeout }
            let result = try await runner.run(cli, host + arguments, timeout)
            return result.status == 0 ? .removed : .failed(DockerCollector.shortReason(result.stderr))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// The command that removes one item, without any force or "all" option except what the build cache needs to run unattended.
    /// A name that starts with "-" is refused, and `--` ends the options anyway.
    static func removeArguments(_ item: DockerItem) -> [String]? {
        switch item {
        case .container(let c): return safe(c.id) ? ["rm", "--", c.id] : nil
        case .volume(let v): return safe(v.name) ? ["volume", "rm", "--", v.name] : nil
        case .image(let i): return safe(i.removeTarget) ? ["image", "rm", "--", i.removeTarget] : nil
        case .cache: return ["builder", "prune", "-f"]
        }
    }

    private static func safe(_ name: String) -> Bool { !name.isEmpty && !name.hasPrefix("-") }

    /// Looks again right before removing. Returns the reason to skip, or nil when it is still unused.
    private func recheck(_ item: DockerItem, cli: String, host: [String]) async throws -> String? {
        switch item {
        case .container(let c):
            guard Self.safe(c.id) else { return "Its name cannot be used safely." }
            let r = try await runner.run(cli, host + ["container", "inspect", "--format", "{{.State.Status}}", "--", c.id], DockerCollector.scanTimeout)
            guard r.status == 0 else { return "It could not be checked. " + DockerCollector.shortReason(r.stderr) }
            let state = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["exited", "created", "dead"].contains(state) ? nil : "It is running again."
        case .volume(let v):
            guard Self.safe(v.name) else { return "Its name cannot be used safely." }
            return try await anyContainer(["--filter", "volume=\(v.name)"], cli: cli, host: host, reason: "A container uses it now.")
        case .image(let i):
            guard Self.safe(i.removeTarget) else { return "Its name cannot be used safely." }
            return try await anyContainer(["--filter", "ancestor=\(i.removeTarget)"], cli: cli, host: host, reason: "A container uses it now.")
        case .cache:
            return nil
        }
    }

    private func anyContainer(_ filter: [String], cli: String, host: [String], reason: String) async throws -> String? {
        let r = try await runner.run(cli, host + ["ps", "-a", "-q"] + filter, DockerCollector.scanTimeout)
        guard r.status == 0 else { return "It could not be checked. " + DockerCollector.shortReason(r.stderr) }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : reason
    }

    // MARK: Messages

    /// "Deleted 3 items" or "Deleted 2 of 4. Could not delete web (Container is running)."
    static func summary(_ outcomes: [DockerRemovalOutcome]) -> String {
        let removed = outcomes.filter { $0.result == .removed }.count
        var problems: [String] = []
        for outcome in outcomes {
            switch outcome.result {
            case .removed: break
            case .skipped(let reason), .failed(let reason): problems.append("\(outcome.item.name) (\(reason))")
            }
        }
        if problems.isEmpty { return removed == 1 ? "Deleted 1 item from Docker" : "Deleted \(removed) items from Docker" }
        let head = removed == 0 ? "Nothing was deleted." : "Deleted \(removed) of \(outcomes.count)."
        return "\(head) Could not delete \(problems.joined(separator: ", "))"
    }
}

/// What the confirmation names before anything is deleted.
struct DockerDeletion: Equatable, Identifiable {
    var items: [DockerItem]
    var id: String { items.map(\.id).joined(separator: ",") }

    var title: String {
        guard let first = items.first else { return "Delete?" }
        if items.count == 1 { return "Delete \(Self.noun(first, count: 1)) “\(first.name)”?" }
        return "Delete \(items.count) \(Self.noun(first, count: items.count))?"
    }

    var message: String {
        guard let first = items.first else { return "" }
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }
        if case .cache = first {
            return "This deletes unused build cache, up to \(DockerFormat.size(total)). Docker keeps cache it still needs, so less space may be freed. It cannot be undone."
        }
        var text: String
        if items.count == 1 {
            text = "This deletes \(first.name)"
        } else {
            let shown = items.prefix(3).map(\.name).joined(separator: ", ")
            text = "This deletes \(items.count) \(Self.noun(first, count: items.count)): \(shown)" + (items.count > 3 ? " and \(items.count - 3) more" : "")
        }
        if total > 0 { text += ", \(DockerFormat.size(total)) in total" }
        text += ". It cannot be undone."
        if case .volume = first { text += " Volumes can hold databases and other data you may want to keep." }
        return text
    }

    static func noun(_ item: DockerItem, count: Int) -> String {
        switch item {
        case .container: count == 1 ? "container" : "containers"
        case .volume: count == 1 ? "volume" : "volumes"
        case .image: count == 1 ? "image" : "images"
        case .cache: "build cache"
        }
    }
}
