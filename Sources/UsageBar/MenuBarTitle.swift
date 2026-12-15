import AppKit
import UsageCore

/// The status item's text, such as "CL 56%  CX 100%  AG 87%". A number turns
/// orange at 75% and red at 90%, and grey while its last refresh failed.
enum MenuBarTitle {
    @MainActor
    static func make(from store: UsageStore) -> NSAttributedString {
        let title = NSMutableAttributedString()
        for (index, provider) in store.providers.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(NSAttributedString(string: provider.tag + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            let (text, color) = value(for: store.states[provider])
            title.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]))
        }
        return title
    }

    private static func value(for state: UsageStore.State?) -> (String, NSColor) {
        let failed = state?.error != nil
        if let percent = state?.usage?.headlinePercent {
            return (UsageFormat.percent(percent), failed ? .tertiaryLabelColor : color(for: Severity(percent: percent)))
        }
        let loading = state?.usage == nil && !failed
        return (loading ? "…" : "–", .secondaryLabelColor)
    }

    private static func color(for severity: Severity) -> NSColor {
        switch severity {
        case .normal: .labelColor
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }
}
