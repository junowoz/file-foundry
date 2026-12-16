import Foundation
import ServiceManagement

enum LaunchAgentError: LocalizedError, Equatable {
    case translocated
    case launchctlFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .translocated: "Move File Foundry to the Applications folder, open it again and turn this on."
        case .launchctlFailed(let status): "macOS did not accept the agent (launchctl exited with status \(status))."
        }
    }
}

/// A plain launch agent: a plist in ~/Library/LaunchAgents that launchd loads, plus `launchctl` to load it right away.
///
/// It is not an `SMAppService` agent on purpose: for an ad-hoc signed app macOS ties that kind of agent to the
/// exact build that registered it and keeps the old build's hash even after unregistering, so every update
/// left the agent blocked (`OS_REASON_CODESIGNING`). A plain agent only refers to the app by its path.
struct LaunchAgent: Sendable {
    typealias Launchctl = @Sendable (_ arguments: [String]) async throws -> Int32

    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    static let realLaunchctl: Launchctl = { arguments in
        try await UpdateProcess.run(executable: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments, timeout: 15).status
    }

    var label: String
    var directory = LaunchAgent.defaultDirectory
    var retryDelay: Duration = .milliseconds(500)
    var launchctl: Launchctl = LaunchAgent.realLaunchctl

    var plistURL: URL { directory.appending(path: "\(label).plist") }
    private var domain: String { "gui/\(getuid())" }

    var isOn: Bool { FileManager.default.fileExists(atPath: plistURL.path) }
    /// The user turned the agent off in System Settings > Login Items.
    var needsApproval: Bool { isOn && SMAppService.statusForLegacyPlist(at: plistURL) == .requiresApproval }

    /// Writes the plist. With `bootstrap` the agent is also loaded now (and removed again if macOS refuses it);
    /// without it launchd only picks the file up at the next login, which matters for `RunAtLoad` agents.
    func install(_ plist: Data, bootstrap: Bool) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try plist.write(to: plistURL, options: .atomic)
        guard bootstrap else { return }
        do {
            try await load()
        } catch {
            try? FileManager.default.removeItem(at: plistURL)
            throw error
        }
    }

    func remove() async throws {
        if isOn { try FileManager.default.removeItem(at: plistURL) }
        _ = try await launchctl(["bootout", "\(domain)/\(label)"]) // fails when it is not loaded, which is fine
    }

    /// The installed program arguments, nil when there is no readable plist.
    func installedArguments() -> [String]? {
        guard let data = try? Data(contentsOf: plistURL) else { return nil }
        return Self.arguments(of: data)
    }

    /// True when the agent is installed and the file at `index` of its program arguments no longer exists (app moved).
    func pointsAtMissingFile(argumentIndex index: Int = 0) -> Bool {
        guard isOn else { return false }
        guard let arguments = installedArguments(), arguments.indices.contains(index) else { return true }
        return !FileManager.default.isExecutableFile(atPath: arguments[index])
    }

    /// `bootout` finishes in the background, so the first `bootstrap` after it can be refused.
    private func load() async throws {
        _ = try await launchctl(["bootout", "\(domain)/\(label)"])
        var status: Int32 = 0
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: retryDelay) }
            status = try await launchctl(["bootstrap", domain, plistURL.path])
            if status == 0 { return }
        }
        throw LaunchAgentError.launchctlFailed(status)
    }

    static func plist(label: String, programArguments: [String], extra: [String: Any]) throws -> Data {
        var root = extra
        root["Label"] = label
        root["ProgramArguments"] = programArguments
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    static func arguments(of plist: Data) -> [String]? {
        let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        return root?["ProgramArguments"] as? [String]
    }

    static func isTranslocated(_ url: URL) -> Bool { url.path.contains("/AppTranslocation/") }

    static func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Starts File Foundry in the menu bar at login. The plist is written without loading it: `RunAtLoad` would start
/// the app right now, and launchd reads the file at the next login anyway.
struct LoginItemAgent: Sendable {
    static let label = "com.junowoz.filefoundry.login"
    static let menuBarFlag = "--menu-bar"

    var agent = LaunchAgent(label: LoginItemAgent.label)
    var appURL = Bundle.main.bundleURL

    /// True when the app was started by the login agent: menu bar item only, no window.
    static func isMenuBarLaunch(_ arguments: [String]) -> Bool { arguments.dropFirst().contains(menuBarFlag) }

    var isOn: Bool { agent.isOn }
    var needsApproval: Bool { agent.needsApproval }
    var plistURL: URL { agent.plistURL }

    func turnOn() async throws {
        guard !LaunchAgent.isTranslocated(appURL) else { throw LaunchAgentError.translocated }
        try await agent.install(try Self.plist(appURL: appURL), bootstrap: false)
    }

    func turnOff() async throws { try await agent.remove() }

    /// The app was moved or renamed: point the agent at this copy. A working agent is left alone.
    func repairIfAppMoved() async throws {
        guard agent.pointsAtMissingFile(argumentIndex: 2) else { return }
        try await turnOn()
    }

    static func plist(appURL: URL) throws -> Data {
        try LaunchAgent.plist(label: label,
                              programArguments: ["/usr/bin/open", "-g", appURL.path, "--args", menuBarFlag],
                              extra: ["RunAtLoad": true, "ProcessType": "Interactive", "LimitLoadToSessionType": "Aqua"])
    }

    /// The app bundle path the agent opens.
    static func target(of plist: Data) -> String? {
        guard let arguments = LaunchAgent.arguments(of: plist), arguments.count > 2 else { return nil }
        return arguments[2]
    }
}
