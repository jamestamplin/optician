import AppKit
import OpticianCore

/// Settings kept in UserDefaults.
enum Settings {
    /// Numbers only in the menu bar, for crowded menu bars.
    static let compactTitle = "compactTitle"
}

/// The status item's text, such as "CL 56%  CX 100%  AG 87%", or "56 100 87"
/// when compact, at 40% of the width. Tools not set up are left out. A number turns
/// orange at 75%, or sooner when projected to run out before it resets; red at
/// 90%; and grey when it is stale: its last refresh failed, or it hasn't
/// refreshed in 15 minutes.
enum MenuBarTitle {
    /// Three polls missed.
    static let staleAfter: TimeInterval = 15 * 60

    @MainActor
    static func make(from store: UsageStore, now: Date, compact: Bool) -> NSAttributedString {
        let title = NSMutableAttributedString()
        for (index, provider) in shownProviders(store).enumerated() {
            if index > 0 { title.append(NSAttributedString(string: compact ? " " : "  ")) }
            if !compact {
                title.append(NSAttributedString(string: provider.tag + " ", attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            }
            var (text, color) = value(for: store.states[provider] ?? .init(), now: now)
            if compact { text = text.replacingOccurrences(of: "%", with: "") }
            title.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]))
        }
        return title
    }

    /// The tools to show: all but those not set up, unless that's every one
    /// (then all, as dashes, so the item never vanishes).
    @MainActor
    private static func shownProviders(_ store: UsageStore) -> [Provider] {
        let available = store.providers.filter { store.states[$0]?.isUnavailable != true }
        return available.isEmpty ? store.providers : available
    }

    /// Names every number, which the compact title leaves to its order, and
    /// counts the agents running.
    @MainActor
    static func tooltip(from store: UsageStore, agents: AgentStore) -> String {
        let limits = shownProviders(store).map { provider in
            let percent = store.states[provider]?.usage?.headlinePercent
            return "\(provider.displayName) \(percent.map(UsageFormat.percent) ?? "–")"
        }
        let running = agents.updatedAt == nil ? [] : ["\(agents.total) agent\(agents.total == 1 ? "" : "s") running"]
        return (limits + running).joined(separator: " · ")
    }

    private static func value(for state: UsageStore.State, now: Date) -> (String, NSColor) {
        guard let percent = state.usage?.headlinePercent else {
            let loading = state.usage == nil && state.error == nil
            return (loading ? "…" : "–", .secondaryLabelColor)
        }
        let stale = state.isStale(at: now, maxAge: staleAfter)
        return (UsageFormat.percent(percent), stale ? .tertiaryLabelColor : color(for: state.headlineSeverity ?? .normal))
    }

    private static func color(for severity: Severity) -> NSColor {
        switch severity {
        case .normal: .labelColor
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }
}
