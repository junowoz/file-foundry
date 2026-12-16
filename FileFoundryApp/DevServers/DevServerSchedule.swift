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

/// The daily launch agent, written to ~/Library/LaunchAgents while the cleanup is on (see `LaunchAgent` for why
/// it is a plain agent and not an `SMAppService` one).
struct DevServerSchedule: Sendable {
    typealias Launchctl = LaunchAgent.Launchctl

    static let label = "com.junowoz.filefoundry.close-forgotten-servers"

    var directory = LaunchAgent.defaultDirectory
    var executable = Bundle.main.executableURL ?? Bundle.main.bundleURL
    var retryDelay: Duration = .milliseconds(500)
    var launchctl: Launchctl = LaunchAgent.realLaunchctl

    private var agent: LaunchAgent { LaunchAgent(label: Self.label, directory: directory, retryDelay: retryDelay, launchctl: launchctl) }

    var plistURL: URL { agent.plistURL }
    var isOn: Bool { agent.isOn }
    var needsApproval: Bool { agent.needsApproval }

    func turnOn() async throws {
        guard !LaunchAgent.isTranslocated(executable) else { throw DevServerScheduleError.translocated }
        do {
            try await agent.install(try Self.plist(executable: executable), bootstrap: true)
        } catch LaunchAgentError.launchctlFailed(let status) {
            throw DevServerScheduleError.launchctlFailed(status)
        }
    }

    func turnOff() async throws { try await agent.remove() }

    /// The app was moved or renamed: point the agent at this copy. A working agent is left alone.
    func repairIfAppMoved() async throws {
        guard agent.pointsAtMissingFile() else { return }
        try await turnOn()
    }

    static func plist(executable: URL) throws -> Data {
        try LaunchAgent.plist(label: label, programArguments: [executable.path, DevServersCommand.flag],
                              extra: ["StartCalendarInterval": ["Hour": 13, "Minute": 0], "ProcessType": "Background"])
    }

    static func target(of plist: Data) -> String? { LaunchAgent.arguments(of: plist)?.first }

    static func openLoginItemsSettings() { LaunchAgent.openLoginItemsSettings() }
}
