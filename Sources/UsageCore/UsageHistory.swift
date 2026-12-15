import Foundation

/// Recent readings of one tool, for projecting when a limit or the credit
/// balance runs out at the current pace.
public struct UsageHistory: Sendable {
    struct Reading: Sendable {
        let date: Date
        let value: Double
    }

    /// How far back the pace is measured.
    static let lookback: TimeInterval = 60 * 60
    /// With less history than this the pace is too noisy to project from.
    static let minimumSpan: TimeInterval = 15 * 60
    /// A fall bigger than this means the window reset.
    static let resetDrop: Double = 5

    private var windows: [String: [Reading]] = [:]
    private var resetTimes: [String: Date?] = [:]
    private var credits: [Reading] = []

    public init() {}

    public mutating func record(_ usage: ProviderUsage, at date: Date) {
        for window in usage.windows {
            var readings = windows[window.label] ?? []
            if let last = readings.last, window.usedPercent < last.value - Self.resetDrop {
                readings = []
            }
            if let previousReset = resetTimes[window.label], !Self.sameTime(previousReset, window.resetsAt) {
                readings = []
            }
            readings.append(Reading(date: date, value: window.usedPercent))
            windows[window.label] = Self.recent(readings, at: date)
            resetTimes[window.label] = window.resetsAt
        }

        guard let balance = usage.creditBalance else {
            credits = []
            return
        }
        if let last = credits.last, balance > last.value + 1 {
            credits = []  // topped up
        }
        credits.append(Reading(date: date, value: balance))
        credits = Self.recent(credits, at: date)
    }

    /// When the window reaches 100% at the last hour's pace; nil unless it is filling up.
    public func runOut(of windowLabel: String) -> Date? {
        Self.projection(windows[windowLabel] ?? [], reaching: 100)
    }

    /// When the credit balance reaches zero at the last hour's pace; nil unless it is falling.
    public func creditsRunOut() -> Date? {
        Self.projection(credits, reaching: 0)
    }

    /// Fits a straight line through the readings and extends it to `target`.
    static func projection(_ readings: [Reading], reaching target: Double) -> Date? {
        guard readings.count >= 3, let first = readings.first, let last = readings.last,
              last.date.timeIntervalSince(first.date) >= minimumSpan else { return nil }

        let times = readings.map { $0.date.timeIntervalSince(first.date) }
        let values = readings.map(\.value)
        let meanTime = times.reduce(0, +) / Double(times.count)
        let meanValue = values.reduce(0, +) / Double(values.count)
        let covariance = zip(times, values).map { ($0 - meanTime) * ($1 - meanValue) }.reduce(0, +)
        let variance = times.map { ($0 - meanTime) * ($0 - meanTime) }.reduce(0, +)
        let perSecond = covariance / variance

        let seconds = (target - last.value) / perSecond
        guard perSecond != 0, seconds.isFinite, seconds > 0 else { return nil }
        return last.date.addingTimeInterval(seconds)
    }

    private static func recent(_ readings: [Reading], at date: Date) -> [Reading] {
        readings.filter { date.timeIntervalSince($0.date) <= lookback }
    }

    /// Reset times a couple of minutes apart are the same reset: some APIs
    /// derive them from "seconds until reset", which jitters between calls.
    private static func sameTime(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 120
        default: false
        }
    }
}
