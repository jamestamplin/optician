import Foundation

/// A notification worth showing.
public struct UsageAlert: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

/// Decides when a change in usage deserves a notification: a window passing
/// 90%, a full window resetting, credits about to run out. Each fires once per
/// episode, however often usage wobbles around the threshold.
public struct AlertTracker: Sendable {
    /// Alert when a window reaches this.
    static let high: Double = 90
    /// A window must fall below this before it can alert again, so usage
    /// wobbling around 90% doesn't alert on every reading.
    static let rearm: Double = 85
    /// Below this, a window that was high has reset.
    static let reset: Double = 50
    /// Warn when credits run out within this.
    static let creditWarning: TimeInterval = 60 * 60
    /// The credit warning re-arms once the projection is this far away, or gone.
    static let creditRearm: TimeInterval = 2 * 60 * 60

    /// Windows at or above `high` whose alert has fired, keyed "provider/label",
    /// with when each resets.
    private var highWindows: [String: Date?] = [:]
    private var seen: Set<Provider> = []
    private var warnedCredits: Set<Provider> = []

    public init() {}

    public mutating func update(_ provider: Provider, usage: ProviderUsage, creditsRunOut: Date?, now: Date) -> [UsageAlert] {
        // The first reading only sets the baseline: launching shouldn't alert
        // about limits that were already full.
        let firstReading = seen.insert(provider).inserted
        var alerts: [UsageAlert] = []

        for window in usage.windows {
            let key = "\(provider.rawValue)/\(window.label)"
            let name = "\(provider.displayName) \(window.label)"
            if window.usedPercent >= Self.high, highWindows[key] == nil {
                highWindows[key] = window.resetsAt
                if !firstReading {
                    let body = window.resetsAt.map { "Resets in \(UsageFormat.countdown(to: $0, from: now))." } ?? ""
                    alerts.append(UsageAlert(title: "\(name) at \(UsageFormat.percent(window.usedPercent))", body: body))
                }
            } else if window.usedPercent < Self.reset, highWindows.removeValue(forKey: key) != nil {
                alerts.append(UsageAlert(title: "\(name) has reset",
                                         body: "Now at \(UsageFormat.percent(window.usedPercent)) used."))
            } else if window.usedPercent < Self.rearm {
                highWindows.removeValue(forKey: key)
            }
        }

        // Claude drops a per-model limit from its response once it resets,
        // rather than reporting 0%. A full window gone after its reset time has
        // reset; gone before it, the response more likely glitched.
        let present = Set(usage.windows.map { "\(provider.rawValue)/\($0.label)" })
        for (key, resetsAt) in highWindows where key.hasPrefix("\(provider.rawValue)/") && !present.contains(key) {
            guard let resetsAt, resetsAt <= now else { continue }
            highWindows.removeValue(forKey: key)
            let label = key.dropFirst(provider.rawValue.count + 1)
            alerts.append(UsageAlert(title: "\(provider.displayName) \(label) has reset", body: "Available again."))
        }

        if let runOut = creditsRunOut, runOut.timeIntervalSince(now) <= Self.creditWarning {
            if warnedCredits.insert(provider).inserted {
                alerts.append(UsageAlert(
                    title: "\(provider.displayName) credits run out in \(UsageFormat.countdown(to: runOut, from: now))",
                    body: "At the last hour's pace."))
            }
        } else if creditsRunOut.map({ $0.timeIntervalSince(now) > Self.creditRearm }) ?? true {
            warnedCredits.remove(provider)
        }
        return alerts
    }
}
