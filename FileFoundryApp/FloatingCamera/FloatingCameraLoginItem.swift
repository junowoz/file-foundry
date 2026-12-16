import Observation

/// "Open at login" for the camera: the state the Camera tab shows around `LoginItemAgent`.
@MainActor @Observable
final class FloatingCameraLoginItem {
    static let shared = FloatingCameraLoginItem()

    private(set) var isOn = false
    private(set) var needsApproval = false
    private(set) var error: String?

    @ObservationIgnored private let agent: LoginItemAgent

    init(agent: LoginItemAgent = LoginItemAgent()) {
        self.agent = agent
        refresh()
    }

    func refresh() {
        isOn = agent.isOn
        needsApproval = agent.needsApproval
    }

    /// At launch: point the agent at this copy of the app if it was moved.
    func reconcileAtLaunch() async {
        do { try await agent.repairIfAppMoved() } catch { self.error = error.localizedDescription }
        refresh()
    }

    func set(_ on: Bool) {
        error = nil
        Task {
            do {
                if on { try await agent.turnOn() } else { try await agent.turnOff() }
            } catch {
                self.error = error.localizedDescription
            }
            refresh()
        }
    }

    func openLoginItemsSettings() { LaunchAgent.openLoginItemsSettings() }
}
