import Foundation
import Observation
import os
import UsageCore

/// Read with: log show --predicate 'subsystem == "local.usagebar"' --info --debug --last 1h
let log = Logger(subsystem: "local.usagebar", category: "app")

/// The latest usage of every tool, refreshed on demand.
@MainActor @Observable
final class UsageStore {
    struct State {
        var usage: ProviderUsage?
        /// The last refresh's error. Earlier usage stays visible alongside it.
        var error: String?
        var updatedAt: Date?
        var isRefreshing = false
    }

    private(set) var states: [Provider: State]
    let providers: [Provider]
    private let sources: [any UsageSource]

    /// Called after every change, for the parts of the app outside SwiftUI.
    @ObservationIgnored var onChange: (() -> Void)?

    init(sources: [any UsageSource]) {
        self.sources = sources
        providers = sources.map(\.provider)
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.provider, State()) })
    }

    var isRefreshing: Bool { states.values.contains(where: \.isRefreshing) }

    /// When the tool refreshed least recently was last refreshed.
    var oldestUpdate: Date? {
        let dates = states.values.map(\.updatedAt)
        return dates.contains(nil) ? nil : dates.compactMap { $0 }.min()
    }

    /// Refreshes every tool not already refreshing, so one that hangs
    /// doesn't hold up the others.
    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for source in sources where states[source.provider]?.isRefreshing == false {
                group.addTask { await self.refresh(source) }
            }
        }
    }

    func refreshIfOlder(than age: TimeInterval) async {
        guard let oldest = oldestUpdate, Date.now.timeIntervalSince(oldest) < age else {
            await refresh()
            return
        }
    }

    private func refresh(_ source: any UsageSource) async {
        let provider = source.provider
        states[provider]?.isRefreshing = true
        onChange?()
        do {
            let usage = try await source.fetch()
            states[provider] = State(usage: usage, error: nil, updatedAt: .now)
            log.info("\(provider.displayName, privacy: .public): \(usage.headlinePercent ?? -1, privacy: .public)% used")
        } catch {
            states[provider]?.error = error.localizedDescription
            log.error("\(provider.displayName, privacy: .public) refresh failed: \(error.localizedDescription, privacy: .public)")
        }
        states[provider]?.isRefreshing = false
        onChange?()
    }
}
