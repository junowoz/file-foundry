import Foundation
import Testing
@testable import FileFoundry

// MARK: - Fixtures

private let anon = String(repeating: "ab12", count: 16)

private func ps(_ rows: [(id: String, name: String, image: String, state: String, status: String, mounts: String)]) -> String {
    rows.map { r in
        let object: [String: String] = ["ID": r.id, "Names": r.name, "Image": r.image, "State": r.state, "Status": r.status, "Mounts": r.mounts]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }.joined(separator: "\n")
}

private let sampleDf = """
{"Images":[
 {"Containers":"0","ID":"sha256:aaaaaaaaaaaa1111","Repository":"node","Tag":"22-bookworm","Size":"1.62GB","UniqueSize":"1.623GB"},
 {"Containers":"0","ID":"sha256:bbbbbbbbbbbb2222","Repository":"<none>","Tag":"<none>","Size":"14.6MB","UniqueSize":"14.56MB"},
 {"Containers":"1","ID":"sha256:cccccccccccc3333","Repository":"postgres","Tag":"18-alpine","Size":"669MB","UniqueSize":"669MB"},
 {"Containers":"0","ID":"sha256:dddddddddddd4444","Repository":"stopped/app","Tag":"latest","Size":"100MB","UniqueSize":"100MB"}],
 "Containers":[],
 "Volumes":[
 {"Name":"\(anon)","Links":"0","Size":"0B"},
 {"Name":"old-data","Links":"0","Size":"23.05MB"},
 {"Name":"pg-data","Links":"1","Size":"1.317GB"},
 {"Name":"stopped-vol","Links":"0","Size":"5MB"}],
 "BuildCache":[
 {"ID":"c1","InUse":"false","Size":"121kB","CacheType":"regular"},
 {"ID":"c2","InUse":"true","Size":"900MB","CacheType":"regular"},
 {"ID":"c3","InUse":"false","Size":"2.5MB","CacheType":"source.local"}]}
"""

private let samplePs = ps([
    (id: "59028438ebbcfull", name: "factory-mail-server", image: "stalwartlabs/stalwart:v0.16.27", state: "exited",
     status: "Exited (0) 12 hours ago", mounts: "pg-data"),
    (id: "0a0a0a0a0a0a", name: "fresh", image: "alpine", state: "created", status: "Created", mounts: ""),
    (id: "1b1b1b1b1b1b", name: "web", image: "postgres:18-alpine", state: "running", status: "Up 10 minutes", mounts: ""),
    (id: "2c2c2c2c2c2c", name: "old-job", image: "stopped/app:latest", state: "exited", status: "Exited (1) 3 days ago", mounts: "stopped-vol")
])

private let cli = "/usr/local/bin/docker"
private let socket = "/Users/me/.orbstack/run/docker.sock"

private func probe(installed: Bool = true, running: Bool = true, accepts: Bool = true, context: String? = "orbstack",
                   host: String = "unix://\(socket)") -> DockerProbe {
    DockerProbe(
        home: "/Users/me",
        isExecutable: { installed && $0 == cli },
        readFile: { path in
            if path == "/Users/me/.docker/config.json" {
                return context.map { Data("{\"currentContext\":\"\($0)\"}".utf8) }
            }
            if path == "/Users/me/.docker/contexts/meta/abc/meta.json", let context {
                return Data("{\"Name\":\"\(context)\",\"Endpoints\":{\"docker\":{\"Host\":\"\(host)\"}}}".utf8)
            }
            return nil
        },
        listDirectory: { $0 == "/Users/me/.docker/contexts/meta" ? ["xyz", "abc"] : [] },
        runningExecutables: { running ? ["/Applications/OrbStack.app/Contents/MacOS/OrbStack"] : ["/bin/zsh"] },
        socketAccepts: { accepts && $0 == socket })
}

/// Records every command and answers with a canned result chosen by the arguments.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[String]] = []
    var calls: [[String]] { lock.withLock { all } }
    let answer: @Sendable ([String]) -> DockerCommandResult
    init(_ answer: @escaping @Sendable ([String]) -> DockerCommandResult) { self.answer = answer }
    var runner: DockerRunner {
        DockerRunner { [self] _, args, _ in
            lock.withLock { all.append(args) }
            return answer(args)
        }
    }
    var removals: [[String]] { calls.filter { $0.contains("rm") || $0.contains("prune") } }
}

private func ok(_ out: String = "") -> DockerCommandResult { DockerCommandResult(status: 0, stdout: out, stderr: "") }
private func fail(_ err: String) -> DockerCommandResult { DockerCommandResult(status: 1, stdout: "", stderr: err) }

private let inventory = try! DockerCollector.inventory(ps: samplePs, df: sampleDf)
private let anonVolume = inventory.volumes.first { $0.name == anon }!
private let oldData = inventory.volumes.first { $0.name == "old-data" }!

// MARK: - Parsing

@Test func stoppedContainersAreListedWithHowLongAgo() {
    #expect(inventory.containers.map(\.name) == ["factory-mail-server", "fresh", "old-job"])
    #expect(inventory.containers[0].detail == "Stopped 12 hours ago")
    #expect(inventory.containers[1].detail == "Never started")
    #expect(inventory.containers[2].detail == "Stopped 3 days ago")
}

@Test func anonymousAndNamedVolumesAreTold() {
    let volumes = inventory.volumes
    let anonymous = volumes.first { $0.name == anon }
    #expect(anonymous?.isAnonymous == true)
    #expect(anonymous?.displayName == "ab12ab12ab12")
    let named = volumes.first { $0.name == "old-data" }
    #expect(named?.isAnonymous == false)
    #expect(named?.displayName == "old-data")
    #expect(named?.bytes == 23_050_000)
}

@Test func volumesInUseAreExcludedEvenWhenOnlyAStoppedContainerMountsThem() {
    let names = inventory.volumes.map(\.name)
    #expect(!names.contains("pg-data"))
    // Docker counts no link, but the stopped container "old-job" mounts it.
    #expect(!names.contains("stopped-vol"))
    #expect(names.contains("old-data"))
}

@Test func imagesInUseAreExcludedIncludingOneUsedOnlyByAStoppedContainer() {
    let names = inventory.images.map(\.displayName)
    #expect(names == ["node:22-bookworm", "bbbbbbbbbbbb"])
    #expect(!names.contains("postgres:18-alpine"))
    // Docker reports 0 containers for it, but the stopped container "old-job" was made from it.
    #expect(!names.contains("stopped/app:latest"))
    #expect(inventory.images[0].removeTarget == "node:22-bookworm")
    #expect(inventory.images[1].removeTarget == "sha256:bbbbbbbbbbbb2222")
}

@Test func buildCacheCountsOnlyRecordsNotInUse() {
    #expect(inventory.cache == DockerBuildCache(bytes: 2_621_000, records: 2))
}

@Test func reclaimableSizeSumsVolumesImagesAndCache() {
    let expected: Int64 = 23_050_000 + 1_623_000_000 + 14_560_000 + 2_621_000
    #expect(inventory.reclaimableBytes == expected)
}

@Test func unreadableOutputIsAnError() {
    #expect(throws: DockerError.self) { try DockerCollector.inventory(ps: samplePs, df: "not json") }
    #expect(throws: DockerError.self) { try DockerCollector.inventory(ps: "oops", df: sampleDf) }
}

// MARK: - Sizes

@Test func sizesParseAndFormat() {
    #expect(DockerCollector.parseBytes("121kB") == 121_000)
    #expect(DockerCollector.parseBytes("1.623GB") == 1_623_000_000)
    #expect(DockerCollector.parseBytes("0B") == 0)
    #expect(DockerCollector.parseBytes("N/A") == nil)
    #expect(DockerFormat.size(Int64(0)) == "0 B")
    #expect(DockerFormat.size(Int64(999)) == "999 B")
    #expect(DockerFormat.size(Int64(121_000)) == "121 kB")
    #expect(DockerFormat.size(Int64(23_050_000)) == "23.1 MB")
    #expect(DockerFormat.size(Int64(1_623_000_000)) == "1.6 GB")
    #expect(DockerFormat.size(nil as Int64?) == "Unknown size")
}

// MARK: - Availability

@Test func engineOffGivesNotRunningAndNeverTouchesTheSocketWhenNoProcess() {
    #expect(DockerCollector.locate(probe(running: false)) == .notRunning)
    #expect(DockerCollector.locate(probe(accepts: false)) == .notRunning)
}

@Test func notInstalledGivesNoSection() async {
    let recorder = Recorder { _ in ok() }
    #expect(await DockerCollector.scan(probe: probe(installed: false), runner: recorder.runner) == .absent)
    #expect(recorder.calls.isEmpty)
}

@Test func engineOffRunsNoCommand() async {
    let recorder = Recorder { _ in ok() }
    #expect(await DockerCollector.scan(probe: probe(running: false), runner: recorder.runner) == .notRunning)
    #expect(recorder.calls.isEmpty)
}

@Test func remoteContextIsRefused() async {
    let remote = probe(host: "ssh://me@server")
    #expect(DockerCollector.locate(remote) == .remote("ssh://me@server"))
    let recorder = Recorder { _ in ok() }
    #expect(await DockerCollector.scan(probe: remote, runner: recorder.runner) == .absent)
    #expect(recorder.calls.isEmpty)
    let tcp = probe(host: "tcp://10.0.0.5:2375")
    #expect(DockerCollector.locate(tcp) == .remote("tcp://10.0.0.5:2375"))
}

@Test func defaultContextUsesTheStandardSocketAndAnUnknownContextIsRefused() {
    #expect(DockerCollector.endpoint(probe(context: nil)) == .unix("/var/run/docker.sock"))
    var unknown = probe()
    unknown.listDirectory = { _ in [] }
    #expect(DockerCollector.locate(unknown) == .remote("context orbstack"))
}

@Test func scanPassesTheCheckedSocketToEveryCommand() async {
    let recorder = Recorder { args in args.contains("ps") ? ok(samplePs) : ok(sampleDf) }
    let result = await DockerCollector.scan(probe: probe(), runner: recorder.runner)
    #expect(result == .inventory(inventory))
    #expect(recorder.calls.count == 2)
    for call in recorder.calls { #expect(Array(call.prefix(2)) == ["-H", "unix://\(socket)"]) }
}

@Test func aDockerErrorIsReportedNotThrown() async {
    let recorder = Recorder { _ in fail("Error response from daemon: boom") }
    let result = await DockerCollector.scan(probe: probe(), runner: recorder.runner)
    guard case .failed(let reason) = result else { Issue.record("expected failure"); return }
    #expect(reason.contains("Boom."))
}

// MARK: - Removing

private func unusedAnswer(_ args: [String]) -> DockerCommandResult {
    if args.contains("inspect") { return ok("exited\n") }
    if args.contains("ps") { return ok("") }
    return ok()
}

@Test func removeArgumentsNeverForce() {
    let container = DockerItem.container(inventory.containers[0])
    let volume = DockerItem.volume(anonVolume)
    let image = DockerItem.image(inventory.images[0])
    #expect(DockerCleaner.removeArguments(container) == ["rm", "--", "59028438ebbcfull"])
    #expect(DockerCleaner.removeArguments(volume) == ["volume", "rm", "--", anon])
    #expect(DockerCleaner.removeArguments(image) == ["image", "rm", "--", "node:22-bookworm"])
    for item in [container, volume, image] {
        let args = DockerCleaner.removeArguments(item) ?? []
        #expect(!args.contains("-f") && !args.contains("--force") && !args.contains("-a") && !args.contains("--all"))
    }
    #expect(DockerCleaner.removeArguments(.cache(DockerBuildCache(bytes: 1, records: 1))) == ["builder", "prune", "-f"])
}

@Test func aNameStartingWithADashCannotBecomeAnOption() async {
    let evil = DockerItem.volume(DockerVolume(name: "--force", bytes: 1))
    #expect(DockerCleaner.removeArguments(evil) == nil)
    let recorder = Recorder(unusedAnswer)
    let outcomes = await DockerCleaner(probe: probe(), runner: recorder.runner).remove([evil])
    #expect(outcomes.first?.result == .skipped("Its name cannot be used safely."))
    #expect(recorder.removals.isEmpty)
}

@Test func recheckSkipsAnItemNowInUse() async {
    let running = Recorder { args in args.contains("inspect") ? ok("running\n") : ok() }
    let c = await DockerCleaner(probe: probe(), runner: running.runner).remove([.container(inventory.containers[0])])
    #expect(c.first?.result == .skipped("It is running again."))
    #expect(running.removals.isEmpty)

    let busy = Recorder { args in args.contains("ps") ? ok("abc123\n") : ok() }
    let items: [DockerItem] = [.volume(anonVolume), .image(inventory.images[0])]
    let outcomes = await DockerCleaner(probe: probe(), runner: busy.runner).remove(items)
    #expect(outcomes.map(\.result) == [.skipped("A container uses it now."), .skipped("A container uses it now.")])
    #expect(busy.removals.isEmpty)
}

@Test func unusedItemsAreRemovedAfterTheRecheck() async {
    let recorder = Recorder(unusedAnswer)
    let items: [DockerItem] = [.container(inventory.containers[0]), .volume(oldData),
                               .image(inventory.images[0]), .cache(inventory.cache!)]
    let outcomes = await DockerCleaner(probe: probe(), runner: recorder.runner).remove(items)
    #expect(outcomes.allSatisfy { $0.result == .removed })
    #expect(recorder.removals.map { Array($0.dropFirst(2)) } == [
        ["rm", "--", "59028438ebbcfull"], ["volume", "rm", "--", "old-data"],
        ["image", "rm", "--", "node:22-bookworm"], ["builder", "prune", "-f"]])
    for call in recorder.calls { #expect(Array(call.prefix(2)) == ["-H", "unix://\(socket)"]) }
}

@Test func partialFailureContinuesAndNamesWhichFailed() async {
    let recorder = Recorder { args in
        if args.contains("rm"), args.contains("old-data") { return fail("Error response from daemon: remove old-data: volume is in use") }
        return unusedAnswer(args)
    }
    let items: [DockerItem] = [.volume(anonVolume), .volume(oldData), .image(inventory.images[0])]
    let outcomes = await DockerCleaner(probe: probe(), runner: recorder.runner).remove(items)
    #expect(outcomes.map(\.result) == [.removed, .failed("Remove old-data: volume is in use."), .removed])
    let summary = DockerCleaner.summary(outcomes)
    #expect(summary == "Deleted 2 of 3. Could not delete old-data (Remove old-data: volume is in use.)")
}

@Test func nothingIsRemovedWhenDockerIsNotRunning() async {
    let recorder = Recorder(unusedAnswer)
    let outcomes = await DockerCleaner(probe: probe(running: false), runner: recorder.runner).remove([.volume(anonVolume)])
    #expect(outcomes.first?.result == .skipped("Docker is not running."))
    #expect(recorder.calls.isEmpty)
}

// MARK: - Confirmation text

@Test func confirmationNamesWhatGoesHowManyAndTheSize() {
    let single = DockerDeletion(items: [.volume(oldData)])
    #expect(single.title == "Delete volume “old-data”?")
    #expect(single.message.contains("23.1 MB"))
    #expect(single.message.contains("cannot be undone"))
    #expect(single.message.contains("databases"))

    let many = DockerDeletion(items: inventory.images.map(DockerItem.image))
    #expect(many.title == "Delete 2 images?")
    #expect(many.message.contains("node:22-bookworm"))
    #expect(many.message.contains("1.6 GB"))
    #expect(!many.message.contains("databases"))

    let cache = DockerDeletion(items: [.cache(inventory.cache!)])
    #expect(cache.message.contains("up to 2.6 MB"))
    #expect(cache.message.contains("cannot be undone"))
}
