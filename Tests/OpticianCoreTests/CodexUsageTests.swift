import Foundation
import Testing
@testable import OpticianCore

struct CodexUsageParsingTests {
    let now = Date(timeIntervalSince1970: 1_797_359_221)

    @Test func namesAWindowFromItsLength() throws {
        #expect(try CodexUsage.parse(Fixtures.codexAnswer, now: now).windows.map(\.label) == ["Weekly"])
    }

    @Test func readsUsedPercent() throws {
        #expect(try CodexUsage.parse(Fixtures.codexAnswer, now: now).headlinePercent == 100)
    }

    @Test func readsTheResetTimestamp() throws {
        let usage = try CodexUsage.parse(Fixtures.codexAnswer, now: now)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_815_767))
    }

    @Test func readsBothWindowsWhenPresent() throws {
        #expect(try CodexUsage.parse(Fixtures.codexTwoWindows, now: now).windows.map(\.label) == ["5-hour", "Weekly"])
    }

    @Test func namesThePlan() throws {
        #expect(try CodexUsage.parse(Fixtures.codexAnswer, now: now).plan == "Pro Max")
    }

    @Test func readsTheCreditBalance() throws {
        #expect(try CodexUsage.parse(Fixtures.codexAnswer, now: now).creditBalance == 1234.5)
    }

    @Test func notesTheLimitAndTheCreditBalance() throws {
        let usage = try CodexUsage.parse(Fixtures.codexAnswer, now: now)
        #expect(usage.notes == ["Limit reached: running on credits", "Credits left: 1,234.50"])
    }

    @Test func leavesNotesEmptyWithinLimitsAndWithoutCredits() throws {
        #expect(try CodexUsage.parse(Fixtures.codexTwoWindows, now: now).notes.isEmpty)
    }

    @Test func numbersWindowsOfUnknownLengthSoTheirLabelsDiffer() throws {
        let output = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10},"secondary":{"usedPercent":20}}}}"# .utf8 + [10])
        #expect(try CodexUsage.parse(output, now: now).windows.map(\.label) == ["Limit", "Limit (2)"])
    }

    @Test func treatsALoginErrorAsNotSignedIn() {
        #expect(throws: UsageError.notLoggedIn(CodexSource.loginHint)) {
            try CodexUsage.parse(Fixtures.codexError("Not logged in. Run codex login."), now: now)
        }
    }

    @Test func treatsAnExpiredLoginAsExpired() {
        #expect(throws: UsageError.tokenExpired(CodexSource.expiredHint)) {
            try CodexUsage.parse(Fixtures.codexError("Your access token has expired"), now: now)
        }
    }

    @Test func passesOtherErrorsOn() {
        #expect(throws: UsageError.unexpectedResponse("backend unavailable")) {
            try CodexUsage.parse(Fixtures.codexError("backend unavailable"), now: now)
        }
    }

    @Test func reportsOutputWithoutAnAnswerAsAnError() {
        #expect(throws: UsageError.self) { try CodexUsage.parse(Data(#"{"id":1,"result":{}}"#.utf8 + [10]), now: now) }
    }
}

struct CodexAnswerDetectionTests {
    @Test func waitsForTheAnswersWholeLine() {
        let partial = Data(#"{"id":1,"result":{}}\#n{"id":2,"result":{"rateLimits""#.utf8)
        #expect(!CodexAppServer.hasAnswer(partial))
    }

    @Test func spotsTheAnswerOnceItsLineIsComplete() {
        #expect(CodexAppServer.hasAnswer(Fixtures.codexAnswer))
    }

    @Test func doesNotMistakeTheHandshakeForTheAnswer() {
        #expect(!CodexAppServer.hasAnswer(Data(#"{"id":1,"result":{}}"#.utf8 + [10])))
    }
}

struct CodexSourceTests {
    @Test func asksCodexAppServerForTheRateLimits() async throws {
        let log = RunnerLog()
        let runner = FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: Fixtures.codexAnswer, stderr: Data())
        }
        let usage = try await CodexSource(tools: FixedTools(), runner: runner).fetch()
        #expect(usage.headlinePercent == 100)
        let command = try #require(log.commands.first)
        #expect(command.arguments == ["app-server"])
        #expect(String(decoding: command.input ?? Data(), as: UTF8.self).contains("account/rateLimits/read"))
        #expect(command.isComplete != nil)
    }

    @Test func reportsNotInstalledWithoutCodex() async {
        let source = CodexSource(tools: FixedTools(available: []), runner: FakeRunner.exiting(0))
        await #expect(throws: UsageError.notInstalled(CodexSource.installHint)) { try await source.fetch() }
    }

    @Test func reportsACrashWithoutAnAnswerAsAFailure() async {
        let source = CodexSource(tools: FixedTools(), runner: FakeRunner.exiting(2, stderr: "error: unexpected argument"))
        await #expect(throws: UsageError.commandFailed("codex app-server: error: unexpected argument")) {
            try await source.fetch()
        }
    }
}
