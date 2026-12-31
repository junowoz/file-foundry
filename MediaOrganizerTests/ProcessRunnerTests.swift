import Foundation
import Testing
@testable import FileFoundry

@Suite struct ProcessRunnerTests {
    /// More than a pipe holds on stdout while stderr stays open and silent, the shape of a yt-dlp download.
    @Test(.timeLimit(.minutes(1))) func aSilentErrorPipeDoesNotStallTheOutput() async throws {
        let lines = LineTail(limit: 30_000)
        let outcome = try await ProcessRunner.run(URL(filePath: "/bin/sh"), [
            "-c", "sleep 0.2; i=0; while [ $i -lt 20000 ]; do echo \"progress $i\"; i=$((i+1)); done",
        ]) { lines.append($0) }
        #expect(outcome.succeeded)
        #expect(lines.text.split(separator: "\n").count == 20_000)
    }

    @Test func splitsLinesAndKeepsTheLastOne() async throws {
        let lines = LineTail(limit: 10)
        let outcome = try await ProcessRunner.run(URL(filePath: "/bin/sh"), [
            "-c", "printf 'one\\r\\ntwo\\n\\nthree'; printf 'ERROR: no\\n' >&2; exit 1",
        ]) { lines.append($0) }
        #expect(lines.text == "one\ntwo\nthree")
        #expect(outcome.stderrTail == "ERROR: no")
        #expect(outcome.status == 1)
    }
}
