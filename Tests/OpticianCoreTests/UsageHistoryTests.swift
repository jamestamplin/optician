import Foundation
import Testing
@testable import OpticianCore

/// Readings of one "Weekly" window, `minutes` after `start`.
struct Readings {
    static let start = Date(timeIntervalSince1970: 1_797_359_221)
    static let reset = start.addingTimeInterval(5 * 86_400)

    static func usage(_ percent: Double, credits: Double? = nil, resetsAt: Date? = reset) -> ProviderUsage {
        ProviderUsage(
            windows: [UsageWindow(label: "Weekly", usedPercent: percent, resetsAt: resetsAt, blocksWholeTool: true)],
            creditBalance: credits)
    }

    static func at(_ minutes: Double) -> Date {
        start.addingTimeInterval(minutes * 60)
    }

    /// Whether `date` is within a second of `expected`: the pace is a
    /// least-squares slope, so projections carry floating-point error.
    static func isClose(_ date: Date?, _ expected: Date) -> Bool {
        guard let date else { return false }
        return abs(date.timeIntervalSince(expected)) < 1
    }

    /// A history fed `percents` at the given minutes.
    static func history(_ points: [(minutes: Double, percent: Double)]) -> UsageHistory {
        var history = UsageHistory()
        for point in points {
            history.record(usage(point.percent), at: at(point.minutes))
        }
        return history
    }
}

struct UsageHistoryTests {
    @Test func projectsWhenAWindowFillsUpAtASteadyPace() {
        // 0.2 points a minute; 46 points left after the last reading → 230 minutes.
        let history = Readings.history([(0, 50), (10, 52), (20, 54)])
        #expect(Readings.isClose(history.runOut(of: "Weekly"), Readings.at(20 + 230)))
    }

    @Test func needsFifteenMinutesOfReadings() {
        let history = Readings.history([(0, 50), (5, 52), (10, 54)])
        #expect(history.runOut(of: "Weekly") == nil)
    }

    @Test func needsThreeReadings() {
        let history = Readings.history([(0, 50), (20, 54)])
        #expect(history.runOut(of: "Weekly") == nil)
    }

    @Test func makesNoProjectionWhenUsageIsFlat() {
        let history = Readings.history([(0, 50), (10, 50), (20, 50)])
        #expect(history.runOut(of: "Weekly") == nil)
    }

    @Test func makesNoProjectionForAFullWindow() {
        let history = Readings.history([(0, 98), (10, 99), (20, 100)])
        #expect(history.runOut(of: "Weekly") == nil)
    }

    @Test func projectsFromReadingsAfterASharpDropAlone() {
        // A drop like this means the window reset; the old pace no longer applies.
        // From 2, 4, 6 over 20 minutes alone: 0.2 points a minute, 94 left → 470 minutes.
        let history = Readings.history([(0, 80), (10, 85), (20, 90), (25, 2), (35, 4), (45, 6)])
        #expect(Readings.isClose(history.runOut(of: "Weekly"), Readings.at(45 + 470)))
    }

    @Test func forgetsReadingsWhenTheResetTimeMoves() {
        var history = Readings.history([(0, 50), (10, 52)])
        history.record(Readings.usage(54, resetsAt: Readings.reset.addingTimeInterval(7 * 86_400)), at: Readings.at(20))
        #expect(history.runOut(of: "Weekly") == nil)
    }

    @Test func measuresPaceOverTheLastHourOnly() {
        // A burst more than an hour ago, then a steady 0.1 points a minute.
        let history = Readings.history([(0, 10), (10, 40), (80, 50), (90, 51), (100, 52)])
        #expect(Readings.isClose(history.runOut(of: "Weekly"), Readings.at(100 + 480)))
    }

    @Test func projectsWhenCreditsRunOut() {
        // 10 credits a minute; 3,800 left → 380 minutes.
        var history = UsageHistory()
        for (minutes, balance) in [(0.0, 4_000.0), (10, 3_900), (20, 3_800)] {
            history.record(Readings.usage(100, credits: balance), at: Readings.at(minutes))
        }
        #expect(Readings.isClose(history.creditsRunOut(), Readings.at(20 + 380)))
    }

    @Test func projectsCreditsFromReadingsAfterATopUpAlone() {
        // From 9,000, 8,900, 8,800 over 20 minutes alone: 10 a minute → 880 minutes.
        var history = UsageHistory()
        for (minutes, balance) in [(0.0, 4_000.0), (10, 3_900), (20, 3_800), (25, 9_000), (35, 8_900), (45, 8_800)] {
            history.record(Readings.usage(100, credits: balance), at: Readings.at(minutes))
        }
        #expect(Readings.isClose(history.creditsRunOut(), Readings.at(45 + 880)))
    }
}

@MainActor
struct UsageStoreProjectionTests {
    final class Clock {
        var now = Readings.start
    }

    func store(_ percents: Double..., clock: Clock, resetsAt: Date = Readings.reset) async -> UsageStore {
        let results = percents.map { Result<ProviderUsage, UsageError>.success(Readings.usage($0, resetsAt: resetsAt)) }
        let store = UsageStore(sources: [ScriptedSource(.claude, results)], now: { clock.now })
        for _ in percents {
            await store.refresh()
            clock.now = clock.now.addingTimeInterval(10 * 60)
        }
        return store
    }

    @Test func marksAWindowProjectedToRunOutBeforeItResets() async {
        let clock = Clock()
        let store = await store(50, 52, 54, clock: clock)
        #expect(Readings.isClose(store.states[.claude]?.runOuts["Weekly"], Readings.at(20 + 230)))
    }

    @Test func leavesOutAProjectionThatFallsAfterTheReset() async {
        let clock = Clock()
        let store = await store(50, 52, 54, clock: clock, resetsAt: Readings.at(60))
        #expect(store.states[.claude]?.runOuts.isEmpty == true)
    }

    @Test func raisesTheHeadlineToAWarningWhenProjectedToRunOut() async {
        let clock = Clock()
        let store = await store(50, 52, 54, clock: clock)
        #expect(store.states[.claude]?.headlineSeverity == .warning)
    }

    @Test func dropsProjectionsWhenARefreshFails() async {
        let clock = Clock()
        let results: [Result<ProviderUsage, UsageError>] = [50, 52, 54].map { .success(Readings.usage($0)) } + [.failure(.rateLimited)]
        let store = UsageStore(sources: [ScriptedSource(.claude, results)], now: { clock.now })
        for _ in results {
            await store.refresh()
            clock.now = clock.now.addingTimeInterval(10 * 60)
        }
        #expect(store.states[.claude]?.runOuts.isEmpty == true)
    }

    @Test func keepsTheHeadlineNormalWithoutAProjection() async {
        let clock = Clock()
        let store = await store(50, 50, 50, clock: clock)
        #expect(store.states[.claude]?.headlineSeverity == .normal)
    }
}
