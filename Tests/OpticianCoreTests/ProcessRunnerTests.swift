import Foundation
import Testing
@testable import OpticianCore

/// Runs real child processes through /bin/sh.
struct ProcessRunnerTests {
    let sh = URL(fileURLWithPath: "/bin/sh")

    func seconds(since start: Date) -> TimeInterval {
        Date().timeIntervalSince(start)
    }

    @Test func capturesOutputErrorsAndStatus() async throws {
        let result = try await ProcessRunner().run(sh, arguments: ["-c", "echo out; echo err >&2; exit 3"], timeout: 5)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "out\n")
        #expect(String(decoding: result.stderr, as: UTF8.self) == "err\n")
        #expect(result.status == 3)
    }

    @Test func stopsAChildThatOverrunsItsTimeout() async {
        let start = Date()
        await #expect(throws: UsageError.self) {
            try await ProcessRunner().run(sh, arguments: ["-c", "sleep 8"], timeout: 0.5)
        }
        #expect(seconds(since: start) < 4)
    }

    @Test func killsAChildThatIgnoresSIGTERM() async {
        let start = Date()
        await #expect(throws: UsageError.self) {
            try await ProcessRunner().run(sh, arguments: ["-c", "trap '' TERM; sleep 8"], timeout: 0.5)
        }
        #expect(seconds(since: start) < 6)
    }

    @Test func returnsWhenABackgroundProcessKeepsThePipeOpen() async throws {
        // The shell exits at once, leaving `sleep` holding its stdout.
        let start = Date()
        let result = try await ProcessRunner().run(sh, arguments: ["-c", "sleep 8 & echo done"], timeout: 10)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "done\n")
        #expect(seconds(since: start) < 4)
    }
}
