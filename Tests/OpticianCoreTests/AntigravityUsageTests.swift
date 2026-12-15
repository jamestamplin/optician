import Foundation
import Testing
@testable import OpticianCore

struct AntigravityUsageParsingTests {
    @Test func labelsEachBucketByModelGroupAndWindow() throws {
        let usage = try AntigravityUsage.parse(Fixtures.antigravityUsage)
        #expect(usage.windows.map(\.label) == [
            "Gemini · Weekly", "Gemini · 5-hour", "Claude & GPT · Weekly", "Claude & GPT · 5-hour",
        ])
    }

    @Test func convertsRemainingFractionToPercentUsed() throws {
        let usage = try AntigravityUsage.parse(Fixtures.antigravityUsage)
        #expect(abs(usage.windows[0].usedPercent - 86.59) < 0.01)
    }

    @Test func headlineIsTheFullestGroupWindow() throws {
        let usage = try AntigravityUsage.parse(Fixtures.antigravityUsage)
        #expect(usage.headlinePercent == usage.windows[0].usedPercent)
    }

    @Test func readsResetTimes() throws {
        let usage = try AntigravityUsage.parse(Fixtures.antigravityUsage)
        #expect(usage.windows[1].resetsAt == Date(timeIntervalSince1970: 1_797_362_140))
    }

    @Test func reportsAResponseWithNoGroupsAsAnError() {
        let body = Data(#"{"status": "SUCCESS", "command": {"data": {"groups": []}}}"#.utf8)
        #expect(throws: UsageError.self) { try AntigravityUsage.parse(body) }
    }

    @Test func skipsABucketWithoutARemainingFraction() throws {
        let body = Data(#"""
        {"status": "SUCCESS", "command": {"data": {"groups": [{"name": "Gemini Models", "buckets": [
          {"id": "a", "window": "weekly"}, {"id": "b", "window": "5h", "remaining_fraction": 0.5}]}]}}}
        """#.utf8)
        #expect(try AntigravityUsage.parse(body).windows.map(\.label) == ["Gemini · 5-hour"])
    }

    @Test func surfacesTheCLIMessageWhenTheCommandFails() {
        #expect(throws: UsageError.unexpectedResponse("Not signed in. Run agy login.")) {
            try AntigravityUsage.parse(Fixtures.antigravityFailure)
        }
    }
}

struct AntigravitySourceTests {
    let agy = URL(fileURLWithPath: "/bin/echo")  // any file that exists

    @Test func runsUsageAsJSON() async throws {
        let runner = FakeRunner { _, arguments in
            #expect(arguments == ["usage", "--json"])
            return CommandResult(status: 0, stdout: Fixtures.antigravityUsage, stderr: Data())
        }
        let usage = try await AntigravitySource(runner: runner, candidates: [missingFile, agy]).fetch()
        #expect(usage.windows.count == 4)
    }

    @Test func reportsNotInstalledWhenNoCandidateExists() async {
        let source = AntigravitySource(runner: FakeRunner.exiting(0), candidates: [missingFile])
        await #expect(throws: UsageError.notInstalled(AntigravitySource.installHint)) { try await source.fetch() }
    }

    @Test func surfacesStderrWhenTheCommandExitsWithAnError() async {
        let source = AntigravitySource(runner: FakeRunner.exiting(1, stderr: "boom\nmore detail"), candidates: [agy])
        await #expect(throws: UsageError.commandFailed("boom")) { try await source.fetch() }
    }
}
