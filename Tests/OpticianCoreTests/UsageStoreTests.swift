import Foundation
import Testing
@testable import OpticianCore

/// Hands out scripted results, one per fetch.
actor Script {
    private var results: [Result<ProviderUsage, UsageError>]

    init(_ results: [Result<ProviderUsage, UsageError>]) {
        self.results = results
    }

    func next() throws -> ProviderUsage {
        try results.removeFirst().get()
    }
}

struct ScriptedSource: UsageSource {
    let provider: Provider
    let script: Script

    init(_ provider: Provider, _ results: Result<ProviderUsage, UsageError>...) {
        self.init(provider, results)
    }

    init(_ provider: Provider, _ results: [Result<ProviderUsage, UsageError>]) {
        self.provider = provider
        script = Script(results)
    }

    func fetch() async throws -> ProviderUsage {
        try await script.next()
    }
}

/// Counts fetches and always answers the same.
struct CountingSource: UsageSource {
    actor Counter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    let provider: Provider
    let result: Result<ProviderUsage, UsageError>
    let counter = Counter()

    func fetch() async throws -> ProviderUsage {
        await counter.increment()
        return try result.get()
    }
}

let sampleUsage = ProviderUsage(windows: [
    UsageWindow(label: "Weekly", usedPercent: 40, resetsAt: nil, blocksWholeTool: true),
])

@MainActor
struct UsageStoreTests {
    @Test func keepsTheLastGoodUsageWhenARefreshFails() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .success(sampleUsage), .failure(.rateLimited))])
        await store.refresh()
        await store.refresh()
        #expect(store.states[.claude]?.usage == sampleUsage)
    }

    @Test func recordsTheErrorOfAFailedRefresh() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .success(sampleUsage), .failure(.rateLimited))])
        await store.refresh()
        await store.refresh()
        #expect(store.states[.claude]?.error == UsageError.rateLimited.localizedDescription)
    }

    @Test func oneFailingToolDoesNotStopTheOthers() async {
        let store = UsageStore(sources: [
            ScriptedSource(.claude, .failure(.http(status: 500))),
            ScriptedSource(.codex, .success(sampleUsage)),
        ])
        await store.refresh()
        #expect(store.states[.codex]?.usage == sampleUsage)
    }

    @Test func countsFailuresInARow() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .failure(.rateLimited), .failure(.rateLimited))])
        await store.refresh()
        await store.refresh()
        #expect(store.states[.claude]?.consecutiveFailures == 2)
    }

    @Test func aSuccessResetsTheFailureCount() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .failure(.rateLimited), .success(sampleUsage))])
        await store.refresh()
        await store.refresh()
        #expect(store.states[.claude]?.consecutiveFailures == 0)
    }

    @Test func remembersWhetherTheLastErrorWasTransient() async {
        let store = UsageStore(sources: [ScriptedSource(.claude, .failure(.tokenExpired("renew")))])
        await store.refresh()
        #expect(store.states[.claude]?.lastErrorIsTransient == false)
    }
}

@MainActor
struct RefreshOnOpenTests {
    final class Clock {
        var now = Readings.start
    }

    @Test func leavesAToolTriedWithinTheAgeAlone() async {
        let clock = Clock()
        let source = CountingSource(provider: .claude, result: .success(sampleUsage))
        let store = UsageStore(sources: [source], now: { clock.now })
        await store.refresh()
        clock.now.addTimeInterval(30)
        await store.refreshStale(olderThan: 60)
        #expect(await source.counter.count == 1)
    }

    @Test func refreshesAToolTriedLongerAgo() async {
        let clock = Clock()
        let source = CountingSource(provider: .claude, result: .success(sampleUsage))
        let store = UsageStore(sources: [source], now: { clock.now })
        await store.refresh()
        clock.now.addTimeInterval(61)
        await store.refreshStale(olderThan: 60)
        #expect(await source.counter.count == 2)
    }

    @Test func leavesAToolAwaitingSetupAlone() async {
        // Retrying can't help until the user installs or signs in, and its own loop keeps checking.
        let clock = Clock()
        let missing = CountingSource(provider: .antigravity, result: .failure(.notInstalled("agy not found")))
        let store = UsageStore(sources: [missing], now: { clock.now })
        await store.refresh()
        clock.now.addTimeInterval(600)
        await store.refreshStale(olderThan: 60)
        #expect(await missing.counter.count == 1)
    }

    @Test func doesNotLetOneMissingToolMakeTheOthersRefetch() async {
        let clock = Clock()
        let claude = CountingSource(provider: .claude, result: .success(sampleUsage))
        let missing = CountingSource(provider: .antigravity, result: .failure(.notInstalled("agy not found")))
        let store = UsageStore(sources: [claude, missing], now: { clock.now })
        await store.refresh()
        for _ in 0..<5 {
            clock.now.addTimeInterval(10)
            await store.refreshStale(olderThan: 60)
        }
        #expect(await claude.counter.count == 1)
    }

    @Test func marksAToolAwaitingSetupUnavailable() async {
        let store = UsageStore(sources: [CountingSource(provider: .codex, result: .failure(.notLoggedIn("sign in")))])
        await store.refresh()
        #expect(store.states[.codex]?.isUnavailable == true)
    }

    @Test func reportsWhenTheLoadedToolsWereLastUpdated() async {
        let clock = Clock()
        let store = UsageStore(sources: [
            CountingSource(provider: .claude, result: .success(sampleUsage)),
            CountingSource(provider: .antigravity, result: .failure(.notInstalled("agy not found"))),
        ], now: { clock.now })
        await store.refresh()
        #expect(store.lastUpdated == Readings.start)
    }
}

struct StalenessTests {
    let now = Date(timeIntervalSince1970: 1_797_359_221)

    func state(updatedAgo seconds: TimeInterval?, error: String? = nil) -> UsageStore.State {
        var state = UsageStore.State()
        state.usage = sampleUsage
        state.updatedAt = seconds.map { now.addingTimeInterval(-$0) }
        state.error = error
        return state
    }

    @Test func recentUsageIsFresh() {
        #expect(!state(updatedAgo: 60).isStale(at: now, maxAge: 900))
    }

    @Test func usageOlderThanTheMaxAgeIsStale() {
        #expect(state(updatedAgo: 901).isStale(at: now, maxAge: 900))
    }

    @Test func usageWhoseLastRefreshFailedIsStale() {
        #expect(state(updatedAgo: 60, error: "offline").isStale(at: now, maxAge: 900))
    }

    @Test func usageNeverRefreshedIsStale() {
        #expect(state(updatedAgo: nil).isStale(at: now, maxAge: 900))
    }
}

struct RefreshScheduleTests {
    @Test func waitsTheNormalIntervalAfterASuccess() {
        #expect(RefreshSchedule.delay(consecutiveFailures: 0, transient: false) == 300)
    }

    @Test(arguments: [(1, 60.0), (2, 120.0), (3, 240.0), (4, 300.0), (9, 300.0)])
    func retriesTransientFailuresSoonerBackingOffToTheInterval(failures: Int, expected: TimeInterval) {
        #expect(RefreshSchedule.delay(consecutiveFailures: failures, transient: true) == expected)
    }

    @Test func waitsTheNormalIntervalForFailuresThatNeedTheUser() {
        #expect(RefreshSchedule.delay(consecutiveFailures: 1, transient: false) == 300)
    }

    @Test(arguments: [
        (UsageError.rateLimited, true), (.http(status: 503), true), (.commandFailed("timed out"), true),
        (.tokenExpired("x"), false), (.notLoggedIn("x"), false), (.notInstalled("x"), false),
        (.unexpectedResponse("x"), false),
    ])
    func classifiesErrors(error: UsageError, transient: Bool) {
        #expect(RefreshSchedule.isTransient(error) == transient)
    }

    @Test func treatsNetworkErrorsAsTransient() {
        #expect(RefreshSchedule.isTransient(URLError(.notConnectedToInternet)))
    }
}
