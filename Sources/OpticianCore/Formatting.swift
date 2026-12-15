import Foundation

public enum UsageFormat {
    /// Time left until `date`, to the two largest units: "49m", "1h 32m", "5d 23h".
    public static func countdown(to date: Date, from now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard !interval.isNaN, interval > 0 else { return "now" }
        // Capped so a nonsense date from an API can't overflow Int and crash.
        let seconds = Int(min(interval, 9_999 * 86_400))
        let minutes = max(1, seconds / 60)
        let (days, hours) = (minutes / 1_440, minutes / 60 % 24)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        // Clamped so a nonsense number from an API can't overflow Int and crash.
        return "\(Int(min(max(value, -9_999), 9_999).rounded()))%"
    }

    /// A plain-text summary of one tool's usage, for `Optician --print`.
    public static func report(_ provider: Provider, _ result: Result<ProviderUsage, Error>, now: Date) -> String {
        let usage: ProviderUsage
        switch result {
        case .success(let value): usage = value
        case .failure(let error): return "\(provider.displayName)\n  \(error.localizedDescription)"
        }
        var lines = [usage.plan.map { "\(provider.displayName) (\($0))" } ?? provider.displayName]
        let width = usage.windows.map(\.label.count).max() ?? 0
        for window in usage.windows {
            var line = "  " + window.label.padding(toLength: width, withPad: " ", startingAt: 0)
                + "  " + percent(window.usedPercent).leftPadded(to: 4)
            if let resetsAt = window.resetsAt { line += "  resets in \(countdown(to: resetsAt, from: now))" }
            lines.append(line)
        }
        lines += usage.notes.map { "  \($0)" }
        return lines.joined(separator: "\n")
    }
}

extension String {
    func leftPadded(to length: Int) -> String {
        String(repeating: " ", count: max(0, length - count)) + self
    }
}

/// Reads ISO 8601 timestamps whatever their fractional seconds. The APIs send
/// anything from none to microseconds, and `ISO8601DateFormatter` accepts
/// only milliseconds; the fraction is dropped, as a reset countdown has no use for it.
enum ISODate {
    static func parse(_ text: String) -> Date? {
        let withoutFraction = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: withoutFraction)
    }
}

extension String {
    /// "out_of_credits" → "out of credits"
    var unsnaked: String { replacingOccurrences(of: "_", with: " ") }
}
