import Foundation
import Testing
@testable import OpticianCore

struct ClaudeUsageParsingTests {
    @Test func labelsEachLimitByWindowAndModel() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        #expect(usage.windows.map(\.label) == ["Weekly", "Weekly · Fable"])
    }

    @Test func aModelScopedLimitDoesNotBlockTheWholeTool() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        #expect(usage.windows.map(\.blocksWholeTool) == [true, false])
    }

    @Test func headlineIgnoresTheModelScopedLimit() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        #expect(usage.headlinePercent == 56)
    }

    @Test func readsResetTimesWithMicrosecondPrecision() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_480_000))
    }

    @Test func notesThatExtraUsageIsOff() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        #expect(usage.notes == ["Extra usage off (out of credits)"])
    }

    @Test func fallsBackToNamedWindowsWithoutALimitsArray() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsageLegacy)
        #expect(usage.windows.map(\.label) == ["5-hour", "Weekly", "Weekly · Opus"])
    }

    @Test func fallsBackToNamedWindowsWhenTheLimitsArrayIsEmpty() throws {
        let body = Data(#"{"seven_day": {"utilization": 40.0, "resets_at": null}, "limits": []}"#.utf8)
        let usage = try ClaudeUsage.parse(body)
        #expect(usage.windows.map(\.label) == ["Weekly"])
    }

    @Test func reportsAResponseWithNoLimitsAsAnError() {
        #expect(throws: UsageError.self) { try ClaudeUsage.parse(Data(#"{"limits": []}"#.utf8)) }
    }

    @Test func namesAScopedLimitWithoutAModelByItsScopeKey() throws {
        let body = Data(#"""
        {"limits": [{"kind": "weekly_scoped", "group": "weekly", "percent": 40,
                     "scope": {"model": null, "surface": "code"}, "scope_key": "claude_code"}]}
        """#.utf8)
        #expect(try ClaudeUsage.parse(body).windows.map(\.label) == ["Weekly · Claude Code"])
    }

    @Test func keepsLimitsThatWouldShareALabelApart() throws {
        let body = Data(#"""
        {"limits": [{"kind": "weekly_all", "group": "weekly", "percent": 56, "scope": null},
                    {"kind": "weekly_scoped", "group": "weekly", "percent": 100, "scope": {"model": null}}]}
        """#.utf8)
        let windows = try ClaudeUsage.parse(body).windows
        #expect(Set(windows.map(\.id)).count == 2)
        #expect(windows.map(\.label) == ["Weekly", "Weekly (2)"])
    }

    @Test func readsALimitWithoutAKind() throws {
        let body = Data(#"{"limits": [{"group": "weekly", "percent": 30}]}"#.utf8)
        #expect(try ClaudeUsage.parse(body).headlinePercent == 30)
    }

    @Test func rejectsANonJSONBody() {
        #expect(throws: UsageError.self) { try ClaudeUsage.parse(Data("<html>".utf8)) }
    }
}

struct ClaudeCredentialsTests {
    @Test func readsTheAccessToken() throws {
        let credentials = try ClaudeCredentials.parse(Fixtures.claudeCredentials)
        #expect(credentials.accessToken == "sk-ant-oat-test")
    }

    @Test func namesThePlanFromTheRateLimitTier() throws {
        let credentials = try ClaudeCredentials.parse(Fixtures.claudeCredentials)
        #expect(credentials.plan == "Max 20x")
    }

    @Test func readsExpiryFromMilliseconds() throws {
        let credentials = try ClaudeCredentials.parse(Fixtures.claudeCredentials)
        #expect(credentials.expiresAt == Date(timeIntervalSince1970: 1_797_480_000))
    }

    @Test func decodesTheHexFormThatSecurityPrintsForNonASCIIItems() throws {
        let hex = Fixtures.claudeCredentials.map { String(format: "%02x", $0) }.joined() + "\n"
        let credentials = try ClaudeCredentials.parse(Data(hex.utf8))
        #expect(credentials.accessToken == "sk-ant-oat-test")
    }

    @Test func leavesHexLookalikesThatAreNotASCIIUndecoded() {
        // Full-width digits count as hex digits to Character.isHexDigit.
        #expect(throws: UsageError.self) { try ClaudeCredentials.parse(Data("１２".utf8)) }
    }

    @Test func treatsAMissingClaudeLoginAsNotLoggedIn() {
        #expect(throws: UsageError.notLoggedIn(ClaudeSource.loginHint)) {
            try ClaudeCredentials.parse(Data(#"{"mcpOAuth": {}}"#.utf8))
        }
    }
}

struct ClaudeSourceTests {
    let beforeExpiry = Date(timeIntervalSince1970: 1_797_400_000)
    let afterExpiry = Date(timeIntervalSince1970: 1_797_500_000)

    func source(http: FakeHTTP, keychain: FakeRunner = .exiting(0, stdout: Fixtures.claudeCredentials),
                now: Date, file: URL = missingFile) -> ClaudeSource {
        ClaudeSource(runner: keychain, http: http, credentialsFile: file, now: { now })
    }

    @Test func sendsTheTokenAndTheOAuthBetaHeader() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        _ = try await source(http: http, now: beforeExpiry).fetch()
        let request = try #require(await http.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-ant-oat-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
    }

    @Test func attachesThePlanToTheUsage() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        let usage = try await source(http: http, now: beforeExpiry).fetch()
        #expect(usage.plan == "Max 20x")
    }

    @Test func reportsAnExpiredTokenWithoutCallingTheAPI() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        await #expect(throws: UsageError.tokenExpired(ClaudeSource.refreshHint)) {
            try await source(http: http, now: afterExpiry).fetch()
        }
        #expect(await http.requests.isEmpty)
    }

    @Test func treatsA401AsAnExpiredToken() async {
        let http = FakeHTTP(status: 401)
        await #expect(throws: UsageError.tokenExpired(ClaudeSource.refreshHint)) {
            try await source(http: http, now: beforeExpiry).fetch()
        }
    }

    @Test func treatsA429AsRateLimited() async {
        let http = FakeHTTP(status: 429)
        await #expect(throws: UsageError.rateLimited) {
            try await source(http: http, now: beforeExpiry).fetch()
        }
    }

    @Test func fallsBackToTheCredentialsFileWhenTheKeychainHasNoItem() async throws {
        let file = try temporaryFile(Fixtures.claudeCredentials)
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        let usage = try await source(http: http, keychain: .exiting(44), now: beforeExpiry, file: file).fetch()
        #expect(usage.headlinePercent == 56)
    }

    func error(from source: ClaudeSource) async -> Error? {
        do {
            _ = try await source.fetch()
            return nil
        } catch {
            return error
        }
    }

    @Test func reportsAKeychainFailureOtherThanAMissingItemAsTransient() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        let error = try #require(await error(from: source(http: http, keychain: .exiting(51), now: beforeExpiry)))
        #expect(RefreshSchedule.isTransient(error))
    }

    @Test func reportsAKeychainTimeoutAsTransient() async throws {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        let hung = FakeRunner { _, _ in throw UsageError.commandFailed("security timed out after 10s") }
        let error = try #require(await error(from: source(http: http, keychain: hung, now: beforeExpiry)))
        #expect(RefreshSchedule.isTransient(error))
    }

    @Test func prefersTheCredentialsFileOverAKeychainFailure() async throws {
        let file = try temporaryFile(Fixtures.claudeCredentials)
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        let usage = try await source(http: http, keychain: .exiting(51), now: beforeExpiry, file: file).fetch()
        #expect(usage.headlinePercent == 56)
    }

    @Test func reportsNotLoggedInWhenNoCredentialsExist() async {
        let http = FakeHTTP(status: 200, body: Fixtures.claudeUsage)
        await #expect(throws: UsageError.notLoggedIn(ClaudeSource.loginHint)) {
            try await source(http: http, keychain: .exiting(44), now: beforeExpiry).fetch()
        }
    }
}
