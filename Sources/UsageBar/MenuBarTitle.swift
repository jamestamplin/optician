import AppKit
import UsageCore

/// The status item's text, such as "CL 56%  CX 100%  AG 87%". A number turns
/// orange at 75%, or sooner when projected to run out before it resets; red at
/// 90%; and grey when it is stale: its last refresh failed, or it hasn't
/// refreshed in 15 minutes.
enum MenuBarTitle {
    /// Three polls missed.
    static let staleAfter: TimeInterval = 15 * 60

    @MainActor
    static func make(from store: UsageStore, now: Date) -> NSAttributedString {
        let title = NSMutableAttributedString()
        for (index, provider) in store.providers.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(NSAttributedString(string: provider.tag + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            let (text, color) = value(for: store.states[provider] ?? .init(), now: now)
            title.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]))
        }
        return title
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
