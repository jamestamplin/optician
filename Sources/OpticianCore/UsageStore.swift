import Foundation
import Observation
import os

private let log = Logger(subsystem: "local.optician", category: "store")

/// The latest usage of every tool. Each tool polls on its own loop, so one
/// that fails or hangs never holds up the others.
@MainActor @Observable
public final class UsageStore {
    public struct State: Sendable {
        public var usage: ProviderUsage?
        /// The last refresh's error. Earlier usage stays visible alongside it.
        public var error: String?
        public var updatedAt: Date?
        public var isRefreshing = false
        /// Failed refreshes in a row; a success resets it.
        public var consecutiveFailures = 0
        /// Whether the last error could clear by itself, so retrying soon may help.
        public var lastErrorIsTransient = false
        /// Whether the last error says the tool isn't installed or signed in.
        public var needsSetup = false
        /// When a refresh last started, successful or not.
        public var attemptedAt: Date?
        /// For each window projected to run out before it resets (by window id), when, at the last hour's pace.
        public var runOuts: [String: Date] = [:]
        /// When the credit balance runs out at the last hour's pace.
        public var creditsRunOut: Date?

        public init() {}

        /// How alarming a window should look: by how full it is, and at least a
        /// warning when projected to run out before it resets.
        public func severity(of window: UsageWindow) -> Severity {
            runOuts[window.id] == nil ? window.severity : max(window.severity, .warning)
        }

        /// A tool the user hasn't set up (not installed, not signed in) and that
        /// has never loaded: the menu bar leaves it out.
        public var isUnavailable: Bool {
            usage == nil && needsSetup
        }

        /// How alarming the menu bar number should look: the worst headline window.
        public var headlineSeverity: Severity? {
            usage?.headlineWindows.map(severity(of:)).max()
        }

        /// Whether the usage shown can't be trusted as current: never loaded,
        /// last refresh failed, or not refreshed within `maxAge` (a refresh
        /// that hangs raises no error, so age is the only sign).
        public func isStale(at now: Date, maxAge: TimeInterval) -> Bool {
            guard error == nil, let updatedAt else { return true }
            return now.timeIntervalSince(updatedAt) > maxAge
        }
    }

    public private(set) var states: [Provider: State]
    public let providers: [Provider]
    private let sources: [any UsageSource]
    private let now: () -> Date
    @ObservationIgnored private var histories: [Provider: UsageHistory] = [:]
    @ObservationIgnored private var alertTracker = AlertTracker()
    @ObservationIgnored private var pollers: [Task<Void, Never>] = []

    /// Called after every change, for the parts of the app outside SwiftUI.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called with each alert `AlertTracker` raises.
    @ObservationIgnored public var onAlert: ((UsageAlert) -> Void)?

    public init(sources: [any UsageSource], now: @escaping () -> Date = Date.init) {
        self.sources = sources
        self.now = now
        providers = sources.map(\.provider)
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.provider, State()) })
    }

    public var isRefreshing: Bool { states.values.contains(where: \.isRefreshing) }

    /// When the least recently refreshed of the tools that have loaded was
    /// refreshed; nil until one has.
    public var lastUpdated: Date? {
        states.values.compactMap(\.updatedAt).min()
    }

    /// Starts one loop per tool: refresh, wait as `RefreshSchedule` says, repeat.
    public func startPolling() {
        guard pollers.isEmpty else { return }
        pollers = sources.map { source in
            Task {
                while !Task.isCancelled {
                    await refresh(source)
                    let state = states[source.provider] ?? State()
                    let delay = RefreshSchedule.delay(
                        consecutiveFailures: state.consecutiveFailures, transient: state.lastErrorIsTransient)
                    try? await Task.sleep(for: .seconds(delay))
                }
            }
        }
    }

    /// Refreshes every tool now, skipping any already mid-refresh.
    public func refresh() async {
        await refresh(sources)
    }

    /// Refreshes each tool not tried within `age`, for opening the panel.
    /// Skips a tool waiting on the user (not set up, login expired): retrying
    /// can't help, and its own loop keeps checking.
    public func refreshStale(olderThan age: TimeInterval) async {
        let date = now()
        await refresh(sources.filter { source in
            let state = states[source.provider] ?? State()
            let waitingOnUser = state.error != nil && !state.lastErrorIsTransient
            let triedRecently = state.attemptedAt.map { date.timeIntervalSince($0) < age } ?? false
            return !waitingOnUser && !triedRecently
        })
    }

    private func refresh(_ due: [any UsageSource]) async {
        await withTaskGroup(of: Void.self) { group in
            for source in due {
                group.addTask { await self.refresh(source) }
            }
        }
    }

    private func refresh(_ source: any UsageSource) async {
        let provider = source.provider
        guard states[provider]?.isRefreshing == false else { return }
        states[provider]?.isRefreshing = true
        states[provider]?.attemptedAt = now()
        onChange?()
        do {
            let usage = try await source.fetch()
            var state = projected(usage, for: provider)
            state.attemptedAt = states[provider]?.attemptedAt
            states[provider] = state
            for alert in alertTracker.update(provider, usage: usage, creditsRunOut: state.creditsRunOut, now: now()) {
                onAlert?(alert)
            }
            // Notice, not info: info messages aren't reliably kept for `log show`.
            log.notice("\(provider.displayName, privacy: .public): \(usage.headlinePercent ?? -1, privacy: .public)% used")
        } catch {
            states[provider]?.error = error.localizedDescription
            states[provider]?.consecutiveFailures += 1
            states[provider]?.lastErrorIsTransient = RefreshSchedule.isTransient(error)
            states[provider]?.needsSetup = (error as? UsageError)?.needsSetup ?? false
            // Projections extrapolate from current readings; without one, they're guesses.
            states[provider]?.runOuts = [:]
            states[provider]?.creditsRunOut = nil
            log.error("\(provider.displayName, privacy: .public) refresh failed: \(error.localizedDescription, privacy: .public)")
        }
        states[provider]?.isRefreshing = false
        onChange?()
    }
}

extension UsageStore {
    /// Records a successful reading and projects when each limit runs out.
    private func projected(_ usage: ProviderUsage, for provider: Provider) -> State {
        let date = now()
        var history = histories[provider] ?? UsageHistory()
        history.record(usage, at: date)
        histories[provider] = history

        var state = State()
        state.usage = usage
        state.updatedAt = date
        // A projection past the reset doesn't matter: the window empties first.
        // Without a reset, a week out is too far to extrapolate an hour's pace.
        let horizon = date.addingTimeInterval(7 * 86_400)
        for window in usage.windows {
            guard let runOut = history.runOut(of: window.id), runOut < (window.resetsAt ?? horizon) else { continue }
            state.runOuts[window.id] = runOut
        }
        state.creditsRunOut = history.creditsRunOut().flatMap { $0 < horizon ? $0 : nil }
        return state
    }
}

/// How often to refresh a tool.
public enum RefreshSchedule {
    /// Gentle enough for the usage APIs, frequent enough to glance at.
    public static let interval: TimeInterval = 5 * 60
    static let firstRetry: TimeInterval = 60

    /// After a transient failure, retry after 1, 2, then 4 minutes, then fall
    /// back to the normal interval. A failure that needs the user (an expired
    /// login, a missing tool) won't clear by retrying, so it waits the full interval.
    public static func delay(consecutiveFailures: Int, transient: Bool) -> TimeInterval {
        guard consecutiveFailures > 0, transient else { return interval }
        let backoff = firstRetry * pow(2, Double(min(consecutiveFailures, 10) - 1))
        return min(interval, backoff)
    }

    /// Whether an error may clear by itself. Errors from outside Optician,
    /// such as a dropped connection, count as transient.
    public static func isTransient(_ error: Error) -> Bool {
        guard let error = error as? UsageError else { return true }
        switch error {
        case .rateLimited, .http, .commandFailed: return true
        case .notInstalled, .notLoggedIn, .tokenExpired, .unexpectedResponse: return false
        }
    }
}
