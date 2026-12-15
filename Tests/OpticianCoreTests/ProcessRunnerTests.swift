import Foundation
import Testing
@testable import OpticianCore

/// Runs real child processes through /bin/sh.
struct ProcessRunnerTests {
    let sh = URL(fileURLWithPath: "/bin/sh")

    func seconds(since start: Date) -> TimeInterval {
        Date().timeIntervalSince(start)
    }

    func run(_ script: String, timeout: TimeInterval = 5, environment: [String: String]? = nil,
             input: Data? = nil, isComplete: (@Sendable (Data) -> Bool)? = nil) async throws -> CommandResult {
        try await ProcessRunner().run(Command(sh, ["-c", script], environment: environment, input: input,
                                              isComplete: isComplete, timeout: timeout))
    }

    @Test func capturesOutputErrorsAndStatus() async throws {
        let result = try await run("echo out; echo err >&2; exit 3")
        #expect(String(decoding: result.stdout, as: UTF8.self) == "out\n")
        #expect(String(decoding: result.stderr, as: UTF8.self) == "err\n")
        #expect(result.status == 3)
    }

    @Test func runsInTheGivenEnvironment() async throws {
        let result = try await run("echo $OPTICIAN_TEST", environment: ["OPTICIAN_TEST": "given", "PATH": "/usr/bin:/bin"])
        #expect(String(decoding: result.stdout, as: UTF8.self) == "given\n")
    }

    @Test func keepsStdinOpenUntilTheAnswerArrives() async throws {
        // Like `codex app-server`: answers, then waits for more input until stdin closes.
        let start = Date()
        let result = try await run("read line; echo \"got $line\"; cat >/dev/null", timeout: 10,
                                   input: Data("hello\n".utf8),
                                   isComplete: { String(decoding: $0, as: UTF8.self).contains("got hello\n") })
        #expect(String(decoding: result.stdout, as: UTF8.self) == "got hello\n")
        #expect(seconds(since: start) < 3)
    }

    @Test func survivesAChildThatExitsBeforeReadingItsInput() async throws {
        // Writing to a closed pipe raises SIGPIPE, which must not take Optician down.
        let result = try await run("exit 0", input: Data(repeating: 65, count: 1_000_000))
        #expect(result.status == 0)
    }

    @Test func stopsAChildThatOverrunsItsTimeout() async {
        let start = Date()
        await #expect(throws: UsageError.self) { try await run("sleep 8", timeout: 0.5) }
        #expect(seconds(since: start) < 4)
    }

    @Test func killsAChildThatIgnoresSIGTERM() async {
        let start = Date()
        await #expect(throws: UsageError.self) { try await run("trap '' TERM; sleep 8", timeout: 0.5) }
        #expect(seconds(since: start) < 7)
    }

    @Test func returnsWhenABackgroundProcessKeepsThePipeOpen() async throws {
        // The shell exits at once, leaving `sleep` holding its stdout.
        let start = Date()
        let result = try await run("sleep 8 & echo done", timeout: 10)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "done\n")
        #expect(seconds(since: start) < 4)
    }
}
