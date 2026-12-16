import Foundation
import ServiceManagement

enum DevServerScheduleError: LocalizedError {
    case translocated
    case launchctlFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .translocated: "Move File Foundry to the Applications folder, open it again and turn this on."
        case .launchctlFailed(let status): "macOS did not accept the daily cleanup (launchctl exited with status \(status))."
        }
    }
}

/// The daily launch agent, written to ~/Library/LaunchAgents while the cleanup is on.
///
/// It is not an `SMAppService` agent on purpose: for an ad-hoc signed app macOS ties that kind of agent to the
/// exact build that registered it and keeps the old build's hash even after unregistering, so every update
/// left the agent blocked (`OS_REASON_CODESIGNING`). A plain agent only refers to the app by its path.
struct DevServerSchedule: Sendable {
    typealias Launchctl = @Sendable (_ arguments: [String]) async throws -> Int32

    static let label = "com.junowoz.filefoundry.close-forgotten-servers"

    var directory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    var executable = Bundle.main.executableURL ?? Bundle.main.bundleURL
    var retryDelay: Duration = .milliseconds(500)
    var launchctl: Launchctl = { arguments in
        try await UpdateProcess.run(executable: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments, timeout: 15).status
    }

    var plistURL: URL { directory.appending(path: "\(Self.label).plist") }
    private var domain: String { "gui/\(getuid())" }

    var isOn: Bool { FileManager.default.fileExists(atPath: plistURL.path) }
    /// The user turned the agent off in System Settings > Login Items.
    var needsApproval: Bool { isOn && SMAppService.statusForLegacyPlist(at: plistURL) == .requiresApproval }

    func turnOn() async throws {
        guard !executable.path.contains("/AppTranslocation/") else { throw DevServerScheduleError.translocated }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.plist(executable: executable).write(to: plistURL, options: .atomic)
        do {
            try await load()
        } catch {
            try? FileManager.default.removeItem(at: plistURL)
            throw error
        }
    }

    func turnOff() async throws {
        if isOn { try FileManager.default.removeItem(at: plistURL) }
        _ = try await launchctl(["bootout", "\(domain)/\(Self.label)"]) // fails when it is not loaded, which is fine
    }

    /// The app was moved or renamed: point the agent at this copy. A working agent is left alone.
    func repairIfAppMoved() async throws {
        guard isOn else { return }
        let target = Self.target(of: try Data(contentsOf: plistURL))
        if let target, FileManager.default.isExecutableFile(atPath: target) { return }
        try await turnOn()
    }

    /// `bootout` finishes in the background, so the first `bootstrap` after it can be refused.
    private func load() async throws {
        _ = try await launchctl(["bootout", "\(domain)/\(Self.label)"])
        var status: Int32 = 0
        for attempt in 0..<5 {
            if attempt > 0 { try await Task.sleep(for: retryDelay) }
            status = try await launchctl(["bootstrap", domain, plistURL.path])
            if status == 0 { return }
        }
        throw DevServerScheduleError.launchctlFailed(status)
    }

    static func plist(executable: URL) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [executable.path, DevServersCommand.flag],
            "StartCalendarInterval": ["Hour": 13, "Minute": 0],
            "ProcessType": "Background"
        ] as [String: Any], format: .xml, options: 0)
    }

    static func target(of plist: Data) -> String? {
        let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        return (root?["ProgramArguments"] as? [String])?.first
    }

    static func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
