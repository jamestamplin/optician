import Foundation
import Testing
@testable import OpticianCore

struct CountdownTests {
    let now = Date(timeIntervalSince1970: 1_797_359_221)

    static let cases: [(seconds: Int, expected: String)] = [
        (49 * 60, "49m"),
        (30, "1m"),
        (92 * 60, "1h 32m"),
        (5 * 86_400 + 23 * 3_600 + 59 * 60, "5d 23h"),
        (-60, "now"),
        (Int.max / 2, "9999d 0h"),  // a nonsense reset date must not crash
    ]

    @Test(arguments: cases)
    func formatsTimeUntilReset(seconds: Int, expected: String) {
        let reset = now.addingTimeInterval(TimeInterval(seconds))
        #expect(UsageFormat.countdown(to: reset, from: now) == expected)
    }
}

struct PercentTests {
    @Test func roundsToAWholePercent() {
        #expect(UsageFormat.percent(86.59) == "87%")
    }

    @Test func showsADashForANumberThatIsNotFinite() {
        #expect(UsageFormat.percent(.infinity) == "–")
    }

    @Test func survivesAnAbsurdlyLargeNumber() {
        #expect(UsageFormat.percent(1e300) == "9999%")
    }
}

struct DistinctWindowTests {
    @Test func numbersRepeatedLabelsAndIDs() {
        let window = UsageWindow(label: "Weekly", usedPercent: 1, resetsAt: nil, blocksWholeTool: true)
        let usage = ProviderUsage(windows: [window, window, window])
        #expect(usage.windows.map(\.label) == ["Weekly", "Weekly (2)", "Weekly (3)"])
        #expect(Set(usage.windows.map(\.id)).count == 3)
    }
}

struct ReportTests {
    let now = Date(timeIntervalSince1970: 1_797_359_221)

    @Test func listsPlanWindowsAndNotes() throws {
        let usage = try ClaudeUsage.parse(Fixtures.claudeUsage)
        let withPlan = ProviderUsage(plan: "Max 20x", windows: usage.windows, notes: usage.notes)
        #expect(UsageFormat.report(.claude, .success(withPlan), now: now) == """
            Claude (Max 20x)
              Weekly           56%  resets in 1d 9h
              Weekly · Fable  100%  resets in 1d 9h
              Extra usage off (out of credits)
            """)
    }

    @Test func showsTheErrorOnFailure() {
        let report = UsageFormat.report(.codex, .failure(UsageError.notLoggedIn("Not signed in.")), now: now)
        #expect(report == "Codex\n  Not signed in.")
    }
}

struct SeverityTests {
    @Test(arguments: [
        (0.0, Severity.normal), (74.4, .normal), (74.5, .warning), (89.4, .warning), (89.5, .critical), (100.0, .critical),
    ])
    // Judged on the whole percent shown, so "90%" is never orange.
    func followsClaudesMeterThresholds(percent: Double, expected: Severity) {
        #expect(Severity(percent: percent) == expected)
    }
}

struct HeadlineTests {
    func window(_ percent: Double, blocks: Bool) -> UsageWindow {
        UsageWindow(label: "w", usedPercent: percent, resetsAt: nil, blocksWholeTool: blocks)
    }

    @Test func isTheFullestWindowThatBlocksTheWholeTool() {
        let usage = ProviderUsage(windows: [window(30, blocks: true), window(100, blocks: false), window(50, blocks: true)])
        #expect(usage.headlinePercent == 50)
    }

    @Test func fallsBackToTheFullestWindowWhenNoneBlocksTheWholeTool() {
        let usage = ProviderUsage(windows: [window(30, blocks: false), window(80, blocks: false)])
        #expect(usage.headlinePercent == 80)
    }

    @Test func isNilWithoutWindows() {
        #expect(ProviderUsage(windows: []).headlinePercent == nil)
    }
}

struct ISODateTests {
    @Test(arguments: [
        "2026-12-17T04:00:00.011157+00:00",
        "2026-12-17T04:00:00Z",
        "2026-12-17T04:00:00.5Z",
        "2026-12-16T23:00:00-05:00",
    ])
    func parsesAnyFractionAndOffset(text: String) {
        #expect(ISODate.parse(text) == Date(timeIntervalSince1970: 1_797_480_000))
    }

    @Test func returnsNilForGarbage() {
        #expect(ISODate.parse("tomorrow") == nil)
    }
}
