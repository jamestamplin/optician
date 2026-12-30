import AppKit
import OpticianCore

/// Settings kept in UserDefaults.
enum Settings {
    /// Numbers only in the menu bar, for crowded menu bars.
    static let compactTitle = "compactTitle"
    static let toolColors = "toolColors"
    static var remoteCPUHost: String? { UserDefaults.standard.object(forKey: "remoteCPUHost") as? String }
    static let remoteAgentsHost = "remoteAgentsHost"

    static func agentSelection(for mac: RemoteMac) -> ToolSelection {
        mac.agentSelection(selection, enabledHost: UserDefaults.standard.string(forKey: remoteAgentsHost))
    }

    @MainActor static func remoteAgents(for mac: RemoteMac?) -> AgentStore? {
        guard let mac else { return nil }
        return AgentStore(sources: mac.agentSources, selection: agentSelection(for: mac))
    }

    static func placementKey(_ provider: Provider) -> String { provider.rawValue + "Placement" }

    static var selection: ToolSelection {
        ToolSelection { provider in
            let value = UserDefaults.standard.string(forKey: placementKey(provider))
            return value.flatMap(ToolSelection.Placement.init(rawValue:)) ?? .menuBar
        }
    }
}

extension Provider {
    private static let copper = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? NSColor(srgbRed: 1, green: 0.62, blue: 0.45, alpha: 1)
                    : NSColor(srgbRed: 0.74, green: 0.30, blue: 0.13, alpha: 1)
    }

    /// Distinguish tools without changing the warning, critical or stale colors.
    var toolColor: NSColor {
        switch self {
        case .claude: Self.copper
        case .codex: .systemBlue
        case .antigravity: .systemPurple
        }
    }
}

/// The status item's text, such as "CL 56%  CX 100%  AG 87%  CPU 74%", or
/// "56 100 87 · 74" when compact. Tools not set up are left out. A number turns
/// orange at 75%, or sooner when projected to run out before it resets; red at
/// 90%; and grey when it is stale: its last refresh failed, or it hasn't
/// refreshed in 15 minutes.
enum MenuBarTitle {
    /// Three polls missed.
    static let staleAfter: TimeInterval = 15 * 60

    @MainActor
    static func make(from store: UsageStore, cpu: CPUStore, now: Date, compact: Bool,
                     toolColors: Bool = false, remote: RemoteCPUStore? = nil) -> NSAttributedString {
        let title = NSMutableAttributedString()
        let providers = store.menuBarProviders
        for (index, provider) in providers.enumerated() {
            if index > 0 { title.append(NSAttributedString(string: compact ? " " : "  ")) }
            let tint = toolColors ? provider.toolColor : nil
            if !compact {
                title.append(NSAttributedString(string: provider.tag + " ", attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: tint ?? NSColor.secondaryLabelColor,
                ]))
            }
            var (text, color) = value(for: store.states[provider] ?? .init(), now: now, tint: tint)
            if compact { text = text.replacingOccurrences(of: "%", with: "") }
            title.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]))
        }
        appendCPU(to: title, label: "CPU", percent: cpu.reading?.totalPercent, compact: compact, missing: "…")
        if let remote {
            appendCPU(to: title, label: "SSH", percent: remote.percent, compact: compact, missing: "–")
        }
        return title
    }

    private static func appendCPU(to title: NSMutableAttributedString, label: String, percent: Double?,
                                  compact: Bool, missing: String) {
        if title.length > 0 {
            if compact {
                title.append(NSAttributedString(string: " · ", attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            } else {
                title.append(NSAttributedString(string: "  "))
            }
        }
        if !compact {
            title.append(NSAttributedString(string: label + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        let (text, textColor): (String, NSColor)
        if let percent {
            let formatted = UsageFormat.percent(percent)
            text = compact ? formatted.replacingOccurrences(of: "%", with: "") : formatted
            textColor = color(for: Severity(percent: percent))
        } else {
            text = missing
            textColor = .secondaryLabelColor
        }
        title.append(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: textColor,
        ]))
    }

    /// Names every number, which the compact title leaves to its order, and
    /// includes CPU load and the agents running.
    @MainActor
    static func tooltip(from store: UsageStore, agents: AgentStore, cpu: CPUStore,
                        remote: RemoteCPUStore? = nil, remoteAgents: AgentStore? = nil) -> String {
        let limits = store.menuBarProviders.map { provider in
            let percent = store.states[provider]?.usage?.headlinePercent
            return "\(provider.displayName) \(percent.map(UsageFormat.percent) ?? "–")"
        }
        var extras: [String] = []
        if let reading = cpu.reading {
            let breakdown = reading.roundedBreakdown
            if breakdown.agents > 0 {
                extras.append("CPU \(breakdown.total)% (\(breakdown.agents)% agents)")
            } else {
                extras.append("CPU \(breakdown.total)%")
            }
        }
        if let remote {
            extras.append("\(remote.host) CPU \(remote.percent.map(UsageFormat.percent) ?? "unavailable")")
        }
        let showRemote = remoteAgents?.providers.isEmpty == false
        if agents.updatedAt != nil, !agents.providers.isEmpty {
            let total = cpu.reading?.totalAgents(providers: agents.providers, known: agents.agents) ?? agents.total
            extras.append("\(total) agent\(total == 1 ? "" : "s") " + (showRemote ? "on this Mac" : "running"))
        }
        if showRemote, let remote, let remoteAgents, remoteAgents.updatedAt != nil {
            let total = remoteAgents.total
            if remoteAgents.errors.isEmpty {
                extras.append("\(total) agent\(total == 1 ? "" : "s") on \(remote.host)")
            } else {
                extras.append("\(remote.host) agent list incomplete")
            }
        }
        return (limits + extras).joined(separator: " · ")
    }

    /// A non-template image keeps the colors on menu bars that tint button text.
    @MainActor static func image(for title: NSAttributedString) -> NSImage {
        let size = title.size()
        let image = NSImage(size: NSSize(width: ceil(size.width), height: 18), flipped: false) { bounds in
            title.draw(at: NSPoint(x: 0, y: floor((bounds.height - size.height) / 2)))
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func value(for state: UsageStore.State, now: Date, tint: NSColor?) -> (String, NSColor) {
        guard let percent = state.usage?.headlinePercent else {
            let loading = state.usage == nil && state.error == nil
            return (loading ? "…" : "–", .secondaryLabelColor)
        }
        let text = UsageFormat.percent(percent)
        if state.isStale(at: now, maxAge: staleAfter) { return (text, .tertiaryLabelColor) }
        let severity = state.headlineSeverity ?? .normal
        return (text, severity == .normal ? tint ?? .labelColor : color(for: severity))
    }

    private static func color(for severity: Severity) -> NSColor {
        switch severity {
        case .normal: .labelColor
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }
}
