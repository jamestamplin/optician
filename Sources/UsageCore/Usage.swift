import Foundation

/// The tools whose plan limits UsageBar tracks.
public enum Provider: String, CaseIterable, Sendable {
    case claude, codex, antigravity

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    /// Two-letter tag shown in the menu bar.
    public var tag: String {
        switch self {
        case .claude: "CL"
        case .codex: "CX"
        case .antigravity: "AG"
        }
    }
}

/// One rate-limit window, normalised to percent used.
public struct UsageWindow: Equatable, Sendable {
    /// Identifies the window from one reading to the next, for history and
    /// alerts. Unique within a `ProviderUsage`, which is not true of labels.
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var resetsAt: Date?
    /// False for a cap that blocks only part of the tool, such as Claude's
    /// weekly limit on one model: hitting it leaves the other models usable.
    public var blocksWholeTool: Bool

    public init(id: String? = nil, label: String, usedPercent: Double, resetsAt: Date?, blocksWholeTool: Bool) {
        self.id = id ?? label
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.blocksWholeTool = blocksWholeTool
    }

    public var severity: Severity { Severity(percent: usedPercent) }
}

/// How close a window is to its limit. The thresholds are the ones Claude's
/// usage API reports for its own meter.
public enum Severity: Comparable, Sendable {
    case normal, warning, critical

    /// Judged on the whole percent shown, so "90%" is never orange.
    public init(percent: Double) {
        switch percent.rounded() {
        case 90...: self = .critical
        case 75...: self = .warning
        default: self = .normal
        }
    }
}

/// Everything known about one tool's limits at one moment.
public struct ProviderUsage: Equatable, Sendable {
    public var plan: String?
    public var windows: [UsageWindow]
    public var notes: [String]
    /// Pay-as-you-go credits left, where the tool has them (Codex).
    public var creditBalance: Double?

    public init(plan: String? = nil, windows: [UsageWindow], notes: [String] = [], creditBalance: Double? = nil) {
        self.plan = plan
        self.windows = Self.distinct(windows)
        self.notes = notes
        self.creditBalance = creditBalance
    }

    /// Numbers repeated ids and labels ("Limit", "Limit (2)"). A response that
    /// names two windows alike would otherwise make them share history,
    /// alerts and a row in the panel.
    static func distinct(_ windows: [UsageWindow]) -> [UsageWindow] {
        var ids: [String: Int] = [:]
        var labels: [String: Int] = [:]
        return windows.map { window in
            var window = window
            ids[window.id, default: 0] += 1
            if let count = ids[window.id], count > 1 { window.id += "#\(count)" }
            labels[window.label, default: 0] += 1
            if let count = labels[window.label], count > 1 { window.label += " (\(count))" }
            return window
        }
    }

    /// The windows the menu bar number speaks for: those that block the whole
    /// tool. When none does (Antigravity limits each model group separately), all of them.
    public var headlineWindows: [UsageWindow] {
        let blocking = windows.filter(\.blocksWholeTool)
        return blocking.isEmpty ? windows : blocking
    }

    /// The number for the menu bar: the fullest headline window.
    public var headlinePercent: Double? {
        headlineWindows.map(\.usedPercent).max()
    }
}

public enum UsageError: Error, Equatable, LocalizedError {
    case notInstalled(String)
    case notLoggedIn(String)
    case tokenExpired(String)
    case rateLimited
    case http(status: Int)
    case unexpectedResponse(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let hint), .notLoggedIn(let hint), .tokenExpired(let hint): hint
        case .rateLimited: "Rate limited by the usage API; will retry."
        case .http(let status): "Usage API returned HTTP \(status)."
        case .unexpectedResponse(let detail): "Unexpected response: \(detail)"
        case .commandFailed(let detail): "Command failed: \(detail)"
        }
    }

    /// The tool isn't installed or signed in, so there is nothing to show until the user sets it up.
    public var needsSetup: Bool {
        switch self {
        case .notInstalled, .notLoggedIn: true
        default: false
        }
    }
}

/// Fetches one tool's current usage.
public protocol UsageSource: Sendable {
    var provider: Provider { get }
    func fetch() async throws -> ProviderUsage
}
