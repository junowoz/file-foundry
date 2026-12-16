import Foundation
import Testing
@testable import FileFoundry

// MARK: - Fixtures

private let uid: UInt32 = 501
private let now = Date(timeIntervalSince1970: 2_000_000_000)
private let hour: TimeInterval = 3600

private func proc(_ pid: Int32, ppid: Int32 = 1, uid: UInt32 = 501, ageHours: Double = 30, path: String = "/usr/local/bin/node",
                  cwd: String? = "/Users/me/app", args: String = "node server.js") -> DevServerProcess {
    DevServerProcess(pid: pid, ppid: ppid, uid: uid, startTime: now.addingTimeInterval(-ageHours * hour),
                     path: path, arguments: args, cwd: cwd)
}

private func snapshot(_ processes: [DevServerProcess], listening: [Int32: Set<Int>] = [:],
                      connections: [DevServerConnection] = []) -> DevServerSnapshot {
    DevServerSnapshot(processes: processes, listening: listening, connections: connections)
}

private func classify(_ s: DevServerSnapshot, ownPid: Int32 = 99_999) -> [ForgottenServer] {
    DevServerClassifier.classify(s, now: now, uid: uid, ownPid: ownPid)
}

private func one(_ p: DevServerProcess, ports: Set<Int> = [3000]) -> [ForgottenServer] {
    classify(snapshot([p], listening: [p.pid: ports]))
}

// MARK: - Qualifying rules

@Test func qualifyingRootIsListedWithItsFacts() {
    let result = one(proc(100, args: "node /Users/me/app/node_modules/.bin/vite --port 3000"), ports: [3000, 24678])
    #expect(result.count == 1)
    #expect(result[0].rootPid == 100)
    #expect(result[0].ports == [3000, 24678])
    #expect(result[0].folder == "/Users/me/app")
    #expect(result[0].name == "node · vite")
    #expect(result[0].status == .manual)
    #expect(!result[0].startedByClaude)
}

@Test func rootMustBeOwnedByTheSameUser() {
    #expect(one(proc(100, uid: 502)).isEmpty)
    #expect(one(proc(100)).count == 1)
}

@Test func rootMustHaveNoLivingParent() {
    let child = proc(100, ppid: 4321)
    #expect(classify(snapshot([proc(4321, ppid: 500, path: "/bin/zsh"), child], listening: [100: [3000]])).isEmpty)
}

@Test func ageBoundaryIsTwentyFourHoursInclusive() {
    #expect(one(proc(100, ageHours: 24)).count == 1)
    #expect(one(proc(100, ageHours: 23.99)).isEmpty)
    #expect(one(proc(100, ageHours: 1)).isEmpty)
}

@Test func onlyKnownRuntimesQualifyCaseInsensitively() {
    for name in ["node", "npm", "npx", "pnpm", "yarn", "bun", "deno", "workerd", "esbuild", "pocketbase", "ruby", "php",
                 "python", "python3", "python3.12", "Node", "WORKERD"] {
        #expect(one(proc(100, path: "/opt/x/\(name)")).count == 1, "\(name)")
    }
    for name in ["nodemon", "pythonista", "java", "postgres", "node-gyp", "zsh", "ruby-lsp"] {
        #expect(one(proc(100, path: "/opt/x/\(name)")).isEmpty, "\(name)")
    }
}

@Test func runtimeNameComesFromThePathNotTheRetitledArguments() {
    #expect(one(proc(100, path: "/opt/homebrew/bin/node", args: "wrangler-dev (worker)")).count == 1)
    #expect(one(proc(100, path: "/usr/bin/java", args: "node server.js")).isEmpty)
    #expect(one(proc(100, path: "/Users/me/My Apps/bin/node")).count == 1) // spaces in the path
}

@Test func treeMustListenOnATcpPort() {
    let p = proc(100)
    #expect(classify(snapshot([p])).isEmpty)
    #expect(classify(snapshot([p], listening: [100: []])).isEmpty)
    #expect(classify(snapshot([p], listening: [999: [3000]])).isEmpty)
}

@Test func aChildCanProvideThePortAndJoinsTheTree() {
    let root = proc(100)
    let child = proc(101, ppid: 100, path: "/x/workerd")
    let grandchild = proc(102, ppid: 101, path: "/x/esbuild")
    let result = classify(snapshot([root, child, grandchild], listening: [102: [8787]]))
    #expect(result.count == 1)
    #expect(result[0].members.map(\.pid) == [100, 101, 102])
    #expect(result[0].members.map(\.start) == [root, child, grandchild].map(\.startTime))
    #expect(result[0].ports == [8787])
}

@Test func missingFactsMeanNotQualifying() {
    #expect(one(proc(100, cwd: nil)).isEmpty)
    var noPath = proc(100); noPath.path = nil
    #expect(one(noPath).isEmpty)
}

@Test func theAppItselfAndItsAncestorsAreNeverListed() {
    let ancestor = proc(100)                              // a node process that launched us
    let me = proc(200, ppid: 100, path: "/Applications/FileFoundry.app/Contents/MacOS/node")
    let s = snapshot([ancestor, me], listening: [100: [3000], 200: [4000]])
    #expect(classify(s, ownPid: 200).isEmpty)
    let alone = snapshot([proc(300)], listening: [300: [3000]])
    #expect(classify(alone, ownPid: 300).isEmpty)
    #expect(classify(alone, ownPid: 301).count == 1)
}

@Test func pidOneAndBelowAreNeverRoots() {
    #expect(classify(snapshot([proc(1)], listening: [1: [3000]])).isEmpty)
    #expect(classify(snapshot([proc(0)], listening: [0: [3000]])).isEmpty)
}

// MARK: - Status

private let claudeCwd = "/private/tmp/claude-501/work"

private func conn(_ pid: Int32, _ host: String = "127.0.0.1", _ port: Int = 3000) -> DevServerConnection {
    DevServerConnection(ownerPid: pid, remoteHost: host, remotePort: port)
}

@Test func connectionFromOutsideTheTreeMakesItInUse() {
    let p = proc(100, cwd: claudeCwd)
    for host in ["127.0.0.1", "[::1]"] {
        let s = snapshot([p, proc(500, ppid: 400, path: "/bin/curl")], listening: [100: [3000]], connections: [conn(500, host)])
        #expect(classify(s).first?.status == .inUse, "\(host)")
    }
    #expect(classify(snapshot([p], listening: [100: [3000]])).first?.status == .automatic)
}

@Test func connectionFromInsideTheTreeDoesNotMakeItInUse() {
    let root = proc(100, cwd: claudeCwd)
    let child = proc(101, ppid: 100)
    let s = snapshot([root, child], listening: [100: [3000]], connections: [conn(101)])
    #expect(classify(s).first?.status == .automatic)
}

@Test func onlyLoopbackConnectionsToTheTreesPortsCountAsInUse() {
    let p = proc(100, cwd: claudeCwd)
    let other = proc(500, ppid: 400, path: "/bin/curl")
    func status(_ c: DevServerConnection) -> DevServerStatus? {
        classify(snapshot([p, other], listening: [100: [3000]], connections: [c])).first?.status
    }
    #expect(status(conn(500, "10.0.0.5", 3000)) == .automatic)      // not loopback
    #expect(status(conn(500, "127.0.0.1", 3001)) == .automatic)     // another port
}

@Test func claudeFolderMatchesByCwdByArgumentsAndByTheFolderItself() {
    #expect(one(proc(100, cwd: "/private/tmp/claude-501/proj")).first?.status == .automatic)
    #expect(one(proc(100, cwd: "/private/tmp/claude-501")).first?.status == .automatic)       // the folder itself
    #expect(one(proc(100, cwd: "/Users/me/repo/.claude/worktrees/abc")).first?.status == .automatic)
    #expect(one(proc(100, cwd: "/Users/me/repo/.claude/worktrees")).first?.status == .automatic)
    #expect(one(proc(100, cwd: "/Users/me/x", args: "node /private/tmp/claude-501/s/server.js")).first?.status == .automatic)
    #expect(one(proc(100, cwd: "/Users/me/x", args: "node /Users/me/r/.claude/worktrees/a/server.js")).first?.status == .automatic)
    #expect(one(proc(100, cwd: "/Users/me/x", args: "node server.js")).first?.status == .manual)
}

@Test func lookalikePathsAreManual() {
    #expect(one(proc(100, cwd: "/private/tmp/claude-5010/work")).first?.status == .manual)
    #expect(one(proc(100, cwd: "/private/tmp/claude-5010")).first?.status == .manual)
    #expect(one(proc(100, cwd: "/private/tmp/claude-50/work")).first?.status == .manual)
    #expect(one(proc(100, cwd: "/Users/me/.claude/worktrees-old/x")).first?.status == .manual)
    #expect(one(proc(100, cwd: "/Users/me/x", args: "node /private/tmp/claude-5010/s.js")).first?.status == .manual)
}

// MARK: - lsof parsing

@Test func lsofOutputIsParsedIncludingIPv6() {
    let output = """
    p100
    f12
    n*:3000
    TST=LISTEN
    TQR=0
    TQS=0
    f13
    n127.0.0.1:3000->127.0.0.1:52000
    TST=ESTABLISHED
    p200
    f9
    n[::1]:8787
    TST=LISTEN
    f10
    n[::1]:52100->[::1]:8787
    TST=ESTABLISHED
    f11
    n[fe80::1]:50000->[2001:db8::2]:443
    TST=ESTABLISHED
    f12
    n127.0.0.1:60000->127.0.0.1:5432
    TST=TIME_WAIT
    p300
    f5
    n*:4000
    TST=LISTEN
    """
    let parsed = DevServerLsofParser.parse(output)
    #expect(parsed.sawProcess)
    #expect(parsed.listening[100] == [3000])
    #expect(parsed.listening[200] == [8787])
    #expect(parsed.listening[300] == [4000])
    #expect(parsed.connections.contains(DevServerConnection(ownerPid: 100, remoteHost: "127.0.0.1", remotePort: 52000)))
    #expect(parsed.connections.contains(DevServerConnection(ownerPid: 200, remoteHost: "[::1]", remotePort: 8787)))
    #expect(parsed.connections.contains(DevServerConnection(ownerPid: 200, remoteHost: "[2001:db8::2]", remotePort: 443)))
    #expect(parsed.connections.count == 3) // TIME_WAIT is ignored
    #expect(DevServerLsofParser.port(of: "*:3000") == 3000)
    #expect(DevServerLsofParser.port(of: "[::1]:8787") == 8787)
    #expect(!DevServerLsofParser.parse("garbage\nnothing").sawProcess)
}

@Test func ipv6ConnectionFromOutsideMarksInUseEndToEnd() {
    let parsed = DevServerLsofParser.parse("p100\nn[::1]:3000\nTST=LISTEN\np500\nn[::1]:52100->[::1]:3000\nTST=ESTABLISHED\n")
    let s = snapshot([proc(100, cwd: claudeCwd), proc(500, ppid: 400, path: "/bin/curl")],
                     listening: parsed.listening, connections: parsed.connections)
    #expect(classify(s).first?.status == .inUse)
}

// MARK: - Closer

private final class FakeProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: [Int32: Date]
    private(set) var signals: [(pid: Int32, sig: Int32)] = []
    var ignoreTerm: Set<Int32> = []

    init(_ members: [DevServerMember]) { starts = Dictionary(uniqueKeysWithValues: members.map { ($0.pid, $0.start) }) }

    func reuse(_ pid: Int32, start: Date) { lock.withLock { starts[pid] = start } }
    func signalled(_ sig: Int32) -> [Int32] { lock.withLock { signals.filter { $0.sig == sig }.map(\.pid) } }

    var control: DevServerProcessControl {
        DevServerProcessControl(
            startTime: { pid in self.lock.withLock { self.starts[pid] } },
            signal: { pid, sig in
                self.lock.withLock {
                    self.signals.append((pid, sig))
                    if sig == SIGKILL || (sig == SIGTERM && !self.ignoreTerm.contains(pid)) { self.starts[pid] = nil }
                }
            })
    }
}

private func server(_ pid: Int32, status: DevServerStatus, extra: [Int32] = []) -> ForgottenServer {
    let start = now.addingTimeInterval(-30 * hour)
    return ForgottenServer(rootPid: pid, rootStart: start,
                           members: ([pid] + extra).map { DevServerMember(pid: $0, start: start.addingTimeInterval(Double($0) / 1000)) },
                           name: "node", folder: "/Users/me/app", ports: [3000], age: 30 * hour, status: status,
                           startedByClaude: status != .manual)
}

private func closer(_ servers: [ForgottenServer], fake: FakeProcesses, history: DevServerHistory? = nil) -> DevServerCloser {
    DevServerCloser(collect: { servers }, control: fake.control, history: history,
                    termTimeout: 0.3, killTimeout: 0.2, pollInterval: 0.02)
}

@Test func closerSignalsEveryMemberAndEscalatesOnlyStubbornOnes() async {
    let s = server(100, status: .automatic, extra: [101, 102])
    let fake = FakeProcesses(s.members)
    fake.ignoreTerm = [102]
    let outcome = await closer([s], fake: fake).close(s, allowed: [.automatic])
    #expect(outcome.result == .closed)
    #expect(Set(fake.signalled(SIGTERM)) == [100, 101, 102])
    #expect(fake.signalled(SIGKILL) == [102])
}

@Test func closerReportsWhatItCouldNotClose() async {
    let s = server(100, status: .automatic)
    let fake = FakeProcesses(s.members)
    let control = DevServerProcessControl(startTime: fake.control.startTime, signal: { _, _ in }) // nothing ever dies
    let c = DevServerCloser(collect: { [s] }, control: control, termTimeout: 0.1, killTimeout: 0.1, pollInterval: 0.02)
    #expect(await c.close(s, allowed: [.automatic]).result == .couldNotClose([100]))
}

@Test func reusedPidIsNeverSignalled() async {
    let s = server(100, status: .automatic, extra: [101])
    let fake = FakeProcesses(s.members)
    fake.reuse(101, start: now) // pid 101 now belongs to another process
    let outcome = await closer([s], fake: fake).close(s, allowed: [.automatic])
    #expect(fake.signalled(SIGTERM) == [100])
    #expect(fake.signalled(SIGKILL).isEmpty)
    #expect(outcome.result == .closed)

    let gone = server(200, status: .automatic)
    let fake2 = FakeProcesses(gone.members)
    fake2.reuse(200, start: now)
    _ = await closer([gone], fake: fake2).close(gone, allowed: [.automatic])
    #expect(fake2.signals.isEmpty)
}

@Test func pidOneAndBelowAreNeverSignalled() async {
    var s = server(100, status: .automatic)
    s.members.append(DevServerMember(pid: 1, start: s.rootStart))
    s.members.append(DevServerMember(pid: 0, start: s.rootStart))
    let fake = FakeProcesses(s.members)
    _ = await closer([s], fake: fake).close(s, allowed: [.automatic])
    #expect(fake.signals.allSatisfy { $0.pid > 1 })
}

@Test func closerRechecksStatusRootAndStartBeforeActing() async {
    let listed = server(100, status: .automatic)
    // Now in use: nothing is signalled.
    let inUse = server(100, status: .inUse)
    let fake = FakeProcesses(listed.members)
    let result = await closer([inUse], fake: fake).close(listed, allowed: [.automatic, .manual]).result
    #expect(result == .skipped("It is in use."))
    #expect(fake.signals.isEmpty)
    // Same pid, different start time (a different process): nothing is signalled.
    var reused = listed
    reused.rootStart = now
    let fake2 = FakeProcesses(listed.members)
    if case .skipped = await closer([reused], fake: fake2).close(listed, allowed: [.automatic]).result {} else { Issue.record("expected skipped") }
    #expect(fake2.signals.isEmpty)
    // Gone entirely.
    if case .skipped = await closer([], fake: fake2).close(listed, allowed: [.automatic]).result {} else { Issue.record("expected skipped") }
    #expect(fake2.signals.isEmpty)
}

@Test func automaticRunNeverTouchesManualOrInUse() async throws {
    let auto = server(100, status: .automatic)
    let manual = server(200, status: .manual)
    let busy = server(300, status: .inUse)
    let fake = FakeProcesses(auto.members + manual.members + busy.members)
    let outcomes = try await closer([auto, manual, busy], fake: fake).closeAutomatic()
    #expect(outcomes.map(\.server.rootPid) == [100])
    #expect(Set(fake.signals.map(\.pid)) == [100])
    // Even when asked directly with the automatic filter, the others are refused.
    let direct = await closer([auto, manual, busy], fake: fake).close(manual, allowed: [.automatic])
    #expect(direct.result == .skipped("It cannot be closed this way."))
    #expect(!fake.signals.map(\.pid).contains(200))
}

@Test func collectorFailureClosesNothing() async {
    struct Boom: Error {}
    let fake = FakeProcesses([])
    let c = DevServerCloser(collect: { throw Boom() }, control: fake.control)
    await #expect(throws: Boom.self) { _ = try await c.closeAutomatic() }
    let s = server(100, status: .automatic)
    if case .skipped = await c.close(s, allowed: [.automatic]).result {} else { Issue.record("expected skipped") }
    #expect(fake.signals.isEmpty)
}

@Test func historyKeepsTheLastHundredAndSkipsNothingClosed() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ff-devservers-\(UUID().uuidString)/history.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let history = DevServerHistory(url: url)
    for i in 0..<105 {
        history.append(DevServerHistoryEntry(date: now, name: "n\(i)", folder: "/f", ports: [i], outcome: "Closed (scheduled)"))
    }
    let entries = history.load()
    #expect(entries.count == 100)
    #expect(entries.first?.name == "n5")
    #expect(entries.last?.name == "n104")

    let s = server(100, status: .automatic)
    let fake = FakeProcesses(s.members)
    _ = await closer([s], fake: fake, history: history).close(s, allowed: [.automatic], trigger: .scheduled)
    #expect(history.load().last?.outcome == "Closed (scheduled)")
    let before = history.load().count
    _ = await closer([], fake: fake, history: history).close(s, allowed: [.automatic])
    #expect(history.load().count == before) // skipped closes are not logged
}

@Test func foundryModuleKeepsOldOrdersWorkingAndAddsDevServers() {
    let old = "cleaner,duplicates,converter,secondScreen"
    let ordered = FoundryModule.ordered(from: old)
    #expect(Array(ordered.prefix(4)) == [.cleaner, .duplicates, .media, .secondScreen])
    #expect(ordered.contains(.devServers))
    #expect(ordered.last == .devServers || ordered.contains(.devServers))
    #expect(FoundryModule.devServers.title == "Dev Servers")
    #expect(FoundryModule.devServers.symbol == "server.rack")
}

private final class FakeLaunchctl: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    private var refusals: Int
    init(refusals: Int = 0) { self.refusals = refusals }
    var log: [String] { lock.withLock { commands } }
    func run(_ arguments: [String]) -> Int32 {
        lock.withLock {
            commands.append(arguments[0])
            guard arguments[0] == "bootstrap", refusals > 0 else { return 0 }
            refusals -= 1
            return 5
        }
    }
}

private func schedule(_ fake: FakeLaunchctl, executable: String = "/bin/ls") -> DevServerSchedule {
    let directory = FileManager.default.temporaryDirectory.appending(path: "ff-schedule-\(UUID().uuidString)")
    return DevServerSchedule(directory: directory, executable: URL(fileURLWithPath: executable), retryDelay: .zero,
                             launchctl: { fake.run($0) })
}

@Test func scheduleWritesAnAgentThatPointsAtTheAppByPath() async throws {
    let fake = FakeLaunchctl(refusals: 2) // bootout still finishing
    let sut = schedule(fake)
    defer { try? FileManager.default.removeItem(at: sut.directory) }
    #expect(!sut.isOn)
    try await sut.turnOn()
    #expect(sut.isOn)
    #expect(fake.log == ["bootout", "bootstrap", "bootstrap", "bootstrap"])
    let root = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: sut.plistURL), format: nil) as? [String: Any])
    #expect(root["ProgramArguments"] as? [String] == ["/bin/ls", "--close-forgotten-servers"])
    #expect(root["StartCalendarInterval"] as? [String: Int] == ["Hour": 13, "Minute": 0])
    try await sut.turnOff()
    #expect(!sut.isOn)
}

@Test func scheduleStaysOffWhenMacOSRefusesOrTheAppIsTranslocated() async {
    let refused = schedule(FakeLaunchctl(refusals: 99))
    defer { try? FileManager.default.removeItem(at: refused.directory) }
    await #expect(throws: DevServerScheduleError.self) { try await refused.turnOn() }
    #expect(!refused.isOn)

    let translocated = schedule(FakeLaunchctl(), executable: "/private/var/folders/x/AppTranslocation/1/d/FileFoundry.app/Contents/MacOS/FileFoundry")
    await #expect(throws: DevServerScheduleError.self) { try await translocated.turnOn() }
    #expect(!translocated.isOn)
}

@Test func scheduleIsRepairedOnlyWhenTheAppMoved() async throws {
    let fake = FakeLaunchctl()
    var sut = schedule(fake, executable: "/nonexistent/FileFoundry")
    defer { try? FileManager.default.removeItem(at: sut.directory) }
    try await sut.repairIfAppMoved() // off: nothing to do
    #expect(fake.log.isEmpty)
    try await sut.turnOn()
    sut.executable = URL(fileURLWithPath: "/bin/ls")
    try await sut.repairIfAppMoved()
    #expect(DevServerSchedule.target(of: try Data(contentsOf: sut.plistURL)) == "/bin/ls")
    let count = fake.log.count
    sut.executable = URL(fileURLWithPath: "/bin/cat")
    try await sut.repairIfAppMoved() // the target still works, so another copy does not take over
    #expect(fake.log.count == count)
}

// MARK: - Integration with a real process

@Test func realChildThatIgnoresSigtermIsEscalatedToSigkill() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sh")
    child.arguments = ["-c", "trap '' TERM; while :; do sleep 0.1; done"]
    try child.run()
    defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
    let pid = child.processIdentifier
    // Wait until the shell is up so that the trap is installed.
    try await Task.sleep(for: .milliseconds(400))
    let start = try #require(DevServerCollector.liveStartTime(pid))
    let s = ForgottenServer(rootPid: pid, rootStart: start, members: [DevServerMember(pid: pid, start: start)],
                            name: "sh", folder: "/tmp", ports: [1], age: 30 * hour, status: .automatic, startedByClaude: true)
    let c = DevServerCloser(collect: { [s] }, control: .live, termTimeout: 0.6, killTimeout: 2, pollInterval: 0.05)
    let outcome = await c.close(s, allowed: [.automatic])
    #expect(outcome.result == .closed)
    child.waitUntilExit()
    #expect(child.terminationReason == .uncaughtSignal)
    #expect(child.terminationStatus == SIGKILL)
}

@Test func liveCollectorSeesThisProcessAndItsOwnFacts() async throws {
    let me = getpid()
    #expect(DevServerCollector.allPids().contains(me))
    #expect(DevServerCollector.executablePath(me) != nil)
    #expect(DevServerCollector.workingDirectory(me) != nil)
    #expect(DevServerCollector.liveStartTime(me) != nil)
    #expect(DevServerCollector.liveStartTime(Int32.max - 1) == nil)
    let args = try await DevServerCollector.readArguments()
    #expect(args[me] != nil)
    let sockets = try await DevServerCollector.readSockets()
    _ = sockets // must be parseable; contents depend on the machine
    // This test process is never a candidate for closing.
    let found = try await DevServerCollector.scan()
    #expect(!found.contains { $0.members.contains { $0.pid == me } })
}

struct DevServerFormatTests {
    @Test func portsAreCappedAtTwo() {
        #expect(DevServerFormat.ports([3000]) == ":3000")
        #expect(DevServerFormat.ports([3000, 3001]) == ":3000 :3001")
        #expect(DevServerFormat.ports([1, 2, 3, 4]) == ":1 :2 +2")
    }

    @Test func nameSkipsPackageManagerWords() {
        let name = { DevServerClassifier.displayName(executable: "node", arguments: $0) }
        #expect(name("node /x/bin/pnpm exec wrangler dev --port 1") == "node · wrangler")
        #expect(name("npm exec vite --config a.ts") == "node · vite")
        #expect(name("node /x/bin/pnpm dev") == "node · dev")
        #expect(name("npm exec") == "node")
    }
}
