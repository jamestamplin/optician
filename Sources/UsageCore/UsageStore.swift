import Foundation
import Observation
import os

private let log = Logger(subsystem: "local.usagebar", category: "store")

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

        public init() {}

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
    @ObservationIgnored private var pollers: [Task<Void, Never>] = []

    /// Called after every change, for the parts of the app outside SwiftUI.
    @ObservationIgnored public var onChange: (() -> Void)?

    public init(sources: [any UsageSource]) {
        self.sources = sources
        providers = sources.map(\.provider)
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.provider, State()) })
    }

    public var isRefreshing: Bool { states.values.contains(where: \.isRefreshing) }

    /// When the tool refreshed least recently was last refreshed; nil until every tool has loaded once.
    public var oldestUpdate: Date? {
        let dates = states.values.map(\.updatedAt)
        return dates.contains(nil) ? nil : dates.compactMap { $0 }.min()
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
        await withTaskGroup(of: Void.self) { group in
            for source in sources {
                group.addTask { await self.refresh(source) }
            }
        }
    }

    public func refreshIfOlder(than age: TimeInterval) async {
        guard let oldest = oldestUpdate, Date.now.timeIntervalSince(oldest) < age else {
            await refresh()
            return
        }
    }

    private func refresh(_ source: any UsageSource) async {
        let provider = source.provider
        guard states[provider]?.isRefreshing == false else { return }
        states[provider]?.isRefreshing = true
        onChange?()
        do {
            let usage = try await source.fetch()
            states[provider] = State(usage: usage, updatedAt: .now)
            log.info("\(provider.displayName, privacy: .public): \(usage.headlinePercent ?? -1, privacy: .public)% used")
        } catch {
            states[provider]?.error = error.localizedDescription
            states[provider]?.consecutiveFailures += 1
            states[provider]?.lastErrorIsTransient = RefreshSchedule.isTransient(error)
            log.error("\(provider.displayName, privacy: .public) refresh failed: \(error.localizedDescription, privacy: .public)")
        }
        states[provider]?.isRefreshing = false
        onChange?()
    }
}

extension UsageStore.State {
    init(usage: ProviderUsage, updatedAt: Date) {
        self.init()
        self.usage = usage
        self.updatedAt = updatedAt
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

    /// Whether an error may clear by itself. Errors from outside UsageBar,
    /// such as a dropped connection, count as transient.
    public static func isTransient(_ error: Error) -> Bool {
        guard let error = error as? UsageError else { return true }
        switch error {
        case .rateLimited, .http, .commandFailed: return true
        case .notInstalled, .notLoggedIn, .tokenExpired, .unexpectedResponse: return false
        }
    }
}
