import Foundation
import Testing
@testable import OpticianCore

struct ClaudeUsageParsingTests {
    let now = Fixtures.claudeCapturedAt

    func parse(_ lines: String...) throws -> ProviderUsage {
        try ClaudeUsage.parse(Fixtures.claudeUsage(lines: lines), now: now)
    }

    @Test func labelsEachLimitByPeriodAndModel() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage, now: now)
        #expect(usage.windows.map(\.label) == ["Weekly", "Weekly · Fable"])
    }

    @Test func aModelScopedLimitDoesNotBlockTheWholeTool() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage, now: now)
        #expect(usage.windows.map(\.blocksWholeTool) == [true, false])
    }

    @Test func headlineIgnoresTheModelScopedLimit() throws {
        #expect(try ClaudeUsage.parse(Fixtures.claudeUsage, now: now).headlinePercent == 61)
    }

    @Test func readsTheResetInItsTimeZone() throws {
        // Dec 16 at 8pm in Los Angeles.
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage, now: now)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_480_000))
    }

    @Test func ignoresLinesThatAreNotLimits() throws {
        // The fixture also carries tips such as "79%  Start fresh when you switch tasks".
        #expect(try ClaudeUsage.parse(Fixtures.claudeUsage, now: now).windows.count == 2)
    }

    @Test func readsASessionLimitWithATimeOnly() throws {
        let usage = try parse("Current session: 23% used · resets 3pm (America/Los_Angeles)")
        #expect(usage.windows.map(\.label) == ["5-hour"])
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_375_600))
    }

    @Test func movesATimeAlreadyPastTodayToTomorrow() throws {
        // At 11:58, "9am" is tomorrow's.
        let usage = try parse("Current session: 5% used · resets 9am (America/Los_Angeles)")
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_440_400))
    }

    @Test func readsMinutesAndFractionalPercentages() throws {
        let usage = try parse("Current week (all models): 61.5% used · resets Dec 16 at 8:30pm (America/Los_Angeles)")
        #expect(usage.windows[0].usedPercent == 61.5)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_481_800))
    }

    @Test func placesAResetInJanuaryInTheNextYear() throws {
        let usage = try ClaudeUsage.parse(
            Fixtures.claudeUsage(lines: ["Current week (all models): 90% used · resets Jan 2 at 8pm (America/Los_Angeles)"]),
            now: Date(timeIntervalSince1970: 1_798_632_000))  // Dec 30
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_798_948_800))
    }

    @Test func leavesTheResetOutWhenThereIsNone() throws {
        #expect(try parse("Current week (all models): 3% used").windows[0].resetsAt == nil)
    }

    @Test func reportsOutputWithNoLimitsAsAnError() {
        // Most likely Claude Code changed its wording.
        #expect(throws: UsageError.self) { try parse("Usage is not available for this account") }
    }

    @Test func reportsAnErrorResult() {
        #expect(throws: UsageError.unexpectedResponse("Something went wrong")) {
            try ClaudeUsage.parse(Fixtures.claudeUsage(lines: ["Something went wrong"], isError: true), now: now)
        }
    }

    @Test func reportsARateLimitedResultAsRateLimited() {
        #expect(throws: UsageError.rateLimited) {
            try ClaudeUsage.parse(Fixtures.claudeUsage(lines: ["Rate limit reached, try later"], isError: true), now: now)
        }
    }

    @Test func rejectsOutputThatIsNotJSON() {
        #expect(throws: UsageError.self) { try ClaudeUsage.parse(Data("Error: unknown option".utf8), now: now) }
    }
}

struct ClaudeLoginTests {
    @Test func namesThePlanFromItsTier() {
        #expect(ClaudeLogin.parse(Fixtures.claudeSignedIn) == ClaudeLogin(loggedIn: true, plan: "Max 20x"))
    }

    @Test func readsASignedOutStatus() {
        #expect(ClaudeLogin.parse(Fixtures.claudeSignedOut)?.loggedIn == false)
    }

    @Test func fallsBackToTheSubscriptionType() {
        #expect(ClaudeLogin.parse(Data(#"{"loggedIn": true, "subscriptionType": "pro"}"#.utf8))?.plan == "Pro")
    }
}

struct ClaudeSourceTests {
    /// Answers `claude auth status` with `status` and `/usage` with `usage`.
    func runner(status: Data = Fixtures.claudeSignedIn, usage: Data = Fixtures.claudeUsage, log: RunnerLog = RunnerLog()) -> FakeRunner {
        FakeRunner { command in
            log.record(command)
            let isStatus = command.arguments.starts(with: ["auth", "status"])
            return CommandResult(status: 0, stdout: isStatus ? status : usage, stderr: Data())
        }
    }

    func source(_ runner: FakeRunner, tools: FixedTools = FixedTools()) -> ClaudeSource {
        ClaudeSource(tools: tools, runner: runner, now: { Fixtures.claudeCapturedAt })
    }

    @Test func asksClaudeCodeForItsUsageAndPlan() async throws {
        let usage = try await source(runner()).fetch()
        #expect(usage.plan == "Max 20x")
        #expect(usage.headlinePercent == 61)
    }

    @Test func runsUsageWithoutSavingASessionOrLoadingHooksOrServers() async throws {
        let log = RunnerLog()
        _ = try await source(runner(log: log)).fetch()
        let arguments = try #require(log.commands.last?.arguments)
        #expect(arguments.starts(with: ["-p", "/usage"]))
        #expect(arguments.contains("--no-session-persistence"))
        #expect(arguments.contains("--strict-mcp-config"))
    }

    @Test func runsClaudeInTheToolsEnvironment() async throws {
        let log = RunnerLog()
        _ = try await source(runner(log: log)).fetch()
        #expect(log.commands.allSatisfy { $0.environment?["PATH"] == "/fake/bin" && $0.executable.path == "/fake/bin/claude" })
    }

    @Test func reportsNotSignedInWithoutAskingForUsage() async {
        let log = RunnerLog()
        await #expect(throws: UsageError.notLoggedIn(ClaudeSource.loginHint)) {
            try await source(runner(status: Fixtures.claudeSignedOut, log: log)).fetch()
        }
        #expect(log.commands.count == 1)
    }

    @Test func reportsNotInstalledWithoutClaude() async {
        await #expect(throws: UsageError.notInstalled(ClaudeSource.installHint)) {
            try await source(runner(), tools: FixedTools(available: [])).fetch()
        }
    }

    @Test func reportsAStatusThatIsNotJSONAsAFailure() async {
        let broken = FakeRunner.exiting(1, stdout: Data(), stderr: "error: unknown command")
        await #expect(throws: UsageError.commandFailed("claude auth status: error: unknown command")) {
            try await source(broken).fetch()
        }
    }
}
