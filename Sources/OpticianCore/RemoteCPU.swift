import Foundation
import Observation

/// One other Mac's overall CPU load. Never ask it for processes or plan limits.
@MainActor @Observable
public final class RemoteCPUStore {
    public let mac: RemoteMac
    public var host: String { mac.host }
    private let now: () -> Date
    private var lastSample: Double?
    private var updatedAt: Date?
    public private(set) var isRefreshing = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored public var onChange: (() -> Void)?

    public init?(host: String?, runner: any CommandRunner = ProcessRunner(), now: @escaping () -> Date = Date.init) {
        guard let mac = RemoteMac(host: host, runner: runner) else { return nil }
        self.mac = mac
        self.now = now
    }

    /// Never present an old reading as current, including just after wake.
    public var percent: Double? {
        guard let updatedAt, (0..<60).contains(now().timeIntervalSince(updatedAt)) else { return nil }
        return lastSample
    }

    public func startPolling() {
        guard poller == nil else { return }
        poller = Task {
            while !Task.isCancelled {
                await refresh()
                let delay = failures == 0 ? 30 : RefreshSchedule.delay(consecutiveFailures: failures, transient: true)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            onChange?()
        }

        let command = mac.command(
            "LC_ALL=C /usr/bin/top -l 2 -s 1 -n 0 -F -stats pid | /usr/bin/grep '^CPU usage:'", timeout: 10)
        let started = now()
        let result = try? await mac.runner.run(command)
        let finished = now()
        guard let result, result.status == 0, (0..<15).contains(finished.timeIntervalSince(started)),
              let value = Self.parse(result.stdout) else {
            lastSample = nil
            failures += 1
            return
        }
        lastSample = value
        updatedAt = finished
        failures = 0
    }

    /// Skip the average since boot and read the one-second interval.
    nonisolated static func parse(_ data: Data) -> Double? {
        let lines = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).filter { $0.hasPrefix("CPU usage:") }
        guard lines.count == 2,
              let match = lines[1].firstMatch(of: /,\s*([0-9]+(?:\.[0-9]+)?)%\s+idle\s*$/),
              let idle = Double(match.1), (0...100).contains(idle) else { return nil }
        return 100 - idle
    }
}
