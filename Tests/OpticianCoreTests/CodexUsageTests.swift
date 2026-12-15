import Foundation
import Testing
@testable import OpticianCore

struct CodexUsageParsingTests {
    let now = Date(timeIntervalSince1970: 1_797_359_221)

    @Test func namesAWindowFromItsLength() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsage, now: now)
        #expect(usage.windows.map(\.label) == ["Weekly"])
    }

    @Test func readsUsedPercent() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsage, now: now)
        #expect(usage.headlinePercent == 100)
    }

    @Test func readsTheResetTimestamp() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsage, now: now)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_815_767))
    }

    @Test func computesTheResetFromSecondsWhenNoTimestampIsGiven() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsageTwoWindows, now: now)
        #expect(usage.windows[0].resetsAt == now.addingTimeInterval(600))
    }

    @Test func readsBothWindowsWhenPresent() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsageTwoWindows, now: now)
        #expect(usage.windows.map(\.label) == ["5-hour", "Weekly"])
    }

    @Test func namesThePlan() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsage, now: now)
        #expect(usage.plan == "Pro Max")
    }

    @Test func notesTheLimitAndTheCreditBalance() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsage, now: now)
        #expect(usage.notes == ["Limit reached: running on credits", "Credits left: 1,234.50"])
    }

    @Test func readsACreditBalanceSentAsANumber() throws {
        let body = Data(#"""
        {"rate_limit": {"limit_reached": true, "primary_window": {"used_percent": 100, "limit_window_seconds": 604800}},
         "credits": {"has_credits": true, "balance": 812.5}}
        """#.utf8)
        #expect(try CodexUsage.parse(body, now: now).creditBalance == 812.5)
    }

    @Test func numbersWindowsOfUnknownLengthSoTheirLabelsDiffer() throws {
        let body = Data(#"{"rate_limit": {"primary_window": {"used_percent": 10}, "secondary_window": {"used_percent": 20}}}"#.utf8)
        #expect(try CodexUsage.parse(body, now: now).windows.map(\.label) == ["Limit", "Limit (2)"])
    }

    @Test func skipsAWindowWithoutUsedPercent() throws {
        let body = Data(#"""
        {"rate_limit": {"primary_window": {"limit_window_seconds": 18000},
                        "secondary_window": {"used_percent": 20, "limit_window_seconds": 604800}}}
        """#.utf8)
        #expect(try CodexUsage.parse(body, now: now).windows.map(\.label) == ["Weekly"])
    }

    @Test func reportsAResponseWithNoWindowsAsAnError() {
        #expect(throws: UsageError.self) { try CodexUsage.parse(Data(#"{"rate_limit": null}"#.utf8), now: now) }
    }

    @Test func leavesNotesEmptyWithinLimitsAndWithoutCredits() throws {
        let usage = try CodexUsage.parse(Fixtures.codexUsageTwoWindows, now: now)
        #expect(usage.notes.isEmpty)
    }
}

struct CodexSourceTests {
    @Test func sendsTheTokenAndAccountID() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.codexUsage)
        let source = CodexSource(authFile: try temporaryFile(Fixtures.codexAuth), http: http)
        _ = try await source.fetch()
        let request = try #require(await http.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer codex-token")
        #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "acct-123")
    }

    @Test func reportsNotLoggedInWithoutAnAuthFile() async {
        let source = CodexSource(authFile: missingFile, http: FakeHTTP(status: 200))
        await #expect(throws: UsageError.notLoggedIn(CodexSource.loginHint)) { try await source.fetch() }
    }

    @Test func explainsThatAnAPIKeyLoginHasNoPlanLimits() async throws {
        let source = CodexSource(authFile: try temporaryFile(Fixtures.codexAuthAPIKey), http: FakeHTTP(status: 200))
        await #expect(throws: UsageError.notLoggedIn(CodexSource.apiKeyHint)) { try await source.fetch() }
    }

    @Test func treatsA401AsAnExpiredToken() async throws {
        let source = CodexSource(authFile: try temporaryFile(Fixtures.codexAuth), http: FakeHTTP(status: 401))
        await #expect(throws: UsageError.tokenExpired(CodexSource.refreshHint)) { try await source.fetch() }
    }
}
