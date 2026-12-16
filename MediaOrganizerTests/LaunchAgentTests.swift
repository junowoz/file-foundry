import Foundation
import Testing
@testable import FileFoundry

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    var log: [String] { lock.withLock { commands } }
    func run(_ arguments: [String]) -> Int32 { lock.withLock { commands.append(arguments[0]) }; return 0 }
}

private func loginAgent(_ recorder: Recorder, app: String = "/bin/ls") -> LoginItemAgent {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ff-login-\(UUID().uuidString)")
    return LoginItemAgent(agent: LaunchAgent(label: LoginItemAgent.label, directory: directory, retryDelay: .zero, launchctl: { recorder.run($0) }),
                          appURL: URL(fileURLWithPath: app))
}

@Test func loginItemWritesThePlistWithoutLoadingIt() async throws {
    let recorder = Recorder()
    let sut = loginAgent(recorder)
    defer { try? FileManager.default.removeItem(at: sut.agent.directory) }
    #expect(!sut.isOn)
    try await sut.turnOn()
    #expect(sut.isOn)
    #expect(recorder.log.isEmpty) // RunAtLoad would start the app now
    let root = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: sut.plistURL), format: nil) as? [String: Any])
    #expect(root["Label"] as? String == "com.junowoz.filefoundry.login")
    #expect(root["RunAtLoad"] as? Bool == true)
    #expect(root["ProcessType"] as? String == "Interactive")
    #expect(root["LimitLoadToSessionType"] as? String == "Aqua")
    #expect(root["ProgramArguments"] as? [String] == ["/usr/bin/open", "-g", "/bin/ls", "--args", "--menu-bar"])
    #expect(LoginItemAgent.menuBarFlag == "--menu-bar")
    try await sut.turnOff()
    #expect(!sut.isOn && recorder.log == ["bootout"])
}

@Test func loginItemRefusesATranslocatedApp() async {
    let sut = loginAgent(Recorder(), app: "/private/var/folders/x/AppTranslocation/1/d/FileFoundry.app")
    defer { try? FileManager.default.removeItem(at: sut.agent.directory) }
    await #expect(throws: LaunchAgentError.translocated) { try await sut.turnOn() }
    #expect(!sut.isOn)
}

@Test func loginItemIsRepairedOnlyWhenTheAppMoved() async throws {
    let recorder = Recorder()
    var sut = loginAgent(recorder, app: "/nonexistent/FileFoundry.app")
    defer { try? FileManager.default.removeItem(at: sut.agent.directory) }
    try await sut.repairIfAppMoved() // off: nothing to do
    #expect(!sut.isOn)
    try await sut.turnOn()
    sut.appURL = URL(fileURLWithPath: "/bin/ls")
    try await sut.repairIfAppMoved()
    #expect(LoginItemAgent.target(of: try Data(contentsOf: sut.plistURL)) == "/bin/ls")
    sut.appURL = URL(fileURLWithPath: "/bin/cat")
    try await sut.repairIfAppMoved() // still works, left alone
    #expect(LoginItemAgent.target(of: try Data(contentsOf: sut.plistURL)) == "/bin/ls")
    #expect(recorder.log.isEmpty)
}

@Test func launchAgentBootstrapsWhenAsked() async throws {
    let recorder = Recorder()
    let directory = FileManager.default.temporaryDirectory.appending(path: "ff-agent-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let agent = LaunchAgent(label: "com.example.test", directory: directory, retryDelay: .zero, launchctl: { recorder.run($0) })
    let plist = try LaunchAgent.plist(label: agent.label, programArguments: ["/bin/ls"], extra: [:])
    try await agent.install(plist, bootstrap: true)
    #expect(recorder.log == ["bootout", "bootstrap"] && agent.isOn)
    #expect(LaunchAgent.arguments(of: plist) == ["/bin/ls"])
    #expect(agent.installedArguments() == ["/bin/ls"])
}
