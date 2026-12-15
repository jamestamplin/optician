import Foundation
import Testing
@testable import UsageCore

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
