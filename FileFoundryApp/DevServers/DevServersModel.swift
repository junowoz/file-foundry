import Foundation
import SwiftUI

@MainActor
final class DevServersModel: ObservableObject {
    @Published private(set) var servers: [ForgottenServer] = []
    @Published private(set) var scanning = false
    @Published private(set) var hasScanned = false
    @Published private(set) var scanError: String?
    @Published private(set) var closing: Set<String> = []
    @Published private(set) var message: String?
    @Published var pendingManualClose: ForgottenServer?

    @Published private(set) var scheduleOn = false
    @Published private(set) var needsApproval = false
    @Published private(set) var scheduleError: String?

    private let schedule = DevServerSchedule()
    let home = NSHomeDirectory()

    var leftByClaude: [ForgottenServer] { servers.filter(\.startedByClaude) }
    var inFolders: [ForgottenServer] { servers.filter { !$0.startedByClaude } }
    var closableAutomatic: [ForgottenServer] { leftByClaude.filter { $0.status == .automatic && !closing.contains($0.id) } }

    // MARK: Scan

    func rescan(clearMessage: Bool = true) async {
        guard !scanning else { return }
        if clearMessage { message = nil }
        scanning = true
        defer { scanning = false; hasScanned = true }
        do {
            servers = try await DevServerCollector.scan()
            scanError = nil
        } catch {
            servers = []
            scanError = error.localizedDescription
        }
    }

    // MARK: Close

    func requestClose(_ server: ForgottenServer) {
        if server.startedByClaude { Task { await close([server]) } } else { pendingManualClose = server }
    }

    func confirmManualClose() {
        guard let server = pendingManualClose else { return }
        pendingManualClose = nil
        Task { await close([server]) }
    }

    func closeAllLeftByClaude() { Task { await close(closableAutomatic) } }

    private func close(_ targets: [ForgottenServer]) async {
        guard !targets.isEmpty else { return }
        closing.formUnion(targets.map(\.id))
        let closer = DevServerCloser.live()
        var closed = 0
        var failed: [String] = []
        for target in targets {
            let outcome = await closer.close(target, allowed: [.automatic, .manual], trigger: .byHand)
            switch outcome.result {
            case .closed: closed += 1
            case .couldNotClose: failed.append(target.name)
            case .skipped(let reason): failed.append("\(target.name) (\(reason))")
            }
        }
        closing.subtract(targets.map(\.id))
        if failed.isEmpty {
            message = closed == 1 ? "Closed 1 server" : "Closed \(closed) servers"
        } else {
            message = "Could not close \(failed.joined(separator: ", "))"
        }
        await rescan(clearMessage: false)
    }

    // MARK: Schedule

    func refreshSchedule() {
        scheduleOn = schedule.isOn
        needsApproval = schedule.needsApproval
    }

    /// At launch: repair the daily cleanup if the app was moved.
    func reconcileScheduleAtLaunch() async {
        do { try await schedule.repairIfAppMoved() } catch { scheduleError = error.localizedDescription }
        refreshSchedule()
    }

    func setSchedule(_ on: Bool) {
        scheduleError = nil
        Task {
            do {
                if on { try await schedule.turnOn() } else { try await schedule.turnOff() }
            } catch {
                scheduleError = error.localizedDescription
            }
            refreshSchedule()
        }
    }

    func openLoginItemsSettings() { DevServerSchedule.openLoginItemsSettings() }
}

enum DevServerFormat {
    static func folder(_ path: String, home: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func age(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600)
        if hours >= 48 { return "\(hours / 24) days" }
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    /// The first two ports, then how many more: some servers open a dozen and would push the name out.
    static func ports(_ ports: [Int]) -> String {
        let shown = ports.prefix(2).map { ":\($0)" }.joined(separator: " ")
        return ports.count > 2 ? "\(shown) +\(ports.count - 2)" : shown
    }
}
