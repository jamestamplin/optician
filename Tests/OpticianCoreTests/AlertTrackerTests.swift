import Foundation
import Testing
@testable import OpticianCore

struct AlertTrackerTests {
    let now = Readings.start

    /// Feeds `percents` to a tracker, one reading each, and returns every alert raised.
    func alerts(_ percents: Double...) -> [UsageAlert] {
        var tracker = AlertTracker()
        return percents.flatMap { tracker.update(.codex, usage: Readings.usage($0), creditsRunOut: nil, now: now) }
    }

    @Test func staysSilentOnTheFirstReadingEvenWhenFull() {
        #expect(alerts(100).isEmpty)
    }

    @Test func alertsWhenAWindowCrosses90Percent() {
        #expect(alerts(80, 91).map(\.title) == ["Codex Weekly at 91%"])
    }

    @Test func saysWhenTheCrossedWindowResets() {
        #expect(alerts(80, 91).first?.body == "Resets in 5d 0h.")
    }

    @Test func alertsOnceWhileAWindowStaysHigh() {
        #expect(alerts(80, 91, 95, 99).count == 1)
    }

    @Test func doesNotRepeatWhileUsageHoversAround90() {
        #expect(alerts(80, 91, 88, 91, 89).count == 1)
    }

    @Test func alertsAgainAfterFallingWellBelow() {
        #expect(alerts(80, 91, 80, 91).count == 2)
    }

    @Test func alertsWhenAFullWindowResets() {
        #expect(alerts(100, 3).map(\.title) == ["Codex Weekly has reset"])
    }

    /// Claude drops a per-model limit from its response once it resets, rather than reporting 0%.
    func claude(fable: Bool, weekly: Double) -> ProviderUsage {
        var windows = [UsageWindow(label: "Weekly", usedPercent: weekly, resetsAt: Readings.reset, blocksWholeTool: true)]
        if fable {
            windows.append(UsageWindow(label: "Weekly · Fable", usedPercent: 100, resetsAt: Readings.reset, blocksWholeTool: false))
        }
        return ProviderUsage(windows: windows)
    }

    @Test func alertsWhenAFullWindowDisappearsAfterItsResetTime() {
        var tracker = AlertTracker()
        _ = tracker.update(.claude, usage: claude(fable: true, weekly: 56), creditsRunOut: nil, now: now)
        let afterReset = Readings.reset.addingTimeInterval(60)
        let raised = tracker.update(.claude, usage: claude(fable: false, weekly: 1), creditsRunOut: nil, now: afterReset)
        #expect(raised.map(\.title) == ["Claude Weekly · Fable has reset"])
    }

    @Test func staysQuietWhenAFullWindowDisappearsBeforeItsResetTime() {
        // Missing early is more likely a glitch in the response than a reset.
        var tracker = AlertTracker()
        _ = tracker.update(.claude, usage: claude(fable: true, weekly: 56), creditsRunOut: nil, now: now)
        #expect(tracker.update(.claude, usage: claude(fable: false, weekly: 57), creditsRunOut: nil, now: now).isEmpty)
    }

    @Test func warnsOnceWhenCreditsRunOutWithinAnHour() {
        var tracker = AlertTracker()
        let soon = now.addingTimeInterval(40 * 60)
        let raised = (0..<3).flatMap { _ in
            tracker.update(.codex, usage: Readings.usage(100, credits: 500), creditsRunOut: soon, now: now)
        }
        #expect(raised.map(\.title) == ["Codex credits run out in 40m"])
    }

    @Test func warnsAboutCreditsAgainAfterThePaceEases() {
        var tracker = AlertTracker()
        let usage = Readings.usage(100, credits: 500)
        let raised = [now.addingTimeInterval(40 * 60), nil, now.addingTimeInterval(30 * 60)].flatMap {
            tracker.update(.codex, usage: usage, creditsRunOut: $0, now: now)
        }
        #expect(raised.count == 2)
    }

    @Test func staysQuietAboutCreditsThatLastMoreThanAnHour() {
        var tracker = AlertTracker()
        let later = now.addingTimeInterval(3 * 3_600)
        #expect(tracker.update(.codex, usage: Readings.usage(100, credits: 500), creditsRunOut: later, now: now).isEmpty)
    }
}

@MainActor
struct UsageStoreAlertTests {
    @Test func passesAlertsToItsHandler() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .success(Readings.usage(80)), .success(Readings.usage(95)))])
        var received: [UsageAlert] = []
        store.onAlert = { received.append($0) }
        await store.refresh()
        await store.refresh()
        #expect(received.map(\.title) == ["Claude Weekly at 95%"])
    }
}
