import Foundation

/// Claude plan limits, read from Claude Code's own `/usage` command, so
/// Optician never touches Claude Code's login.
public enum ClaudeUsage {
    /// `/usage` run the way a script would: nothing saved, no user settings
    /// (so no plugin hooks), no MCP servers. It is a local command: it sends
    /// no prompt and costs nothing.
    static let usageArguments = [
        "-p", "/usage", "--output-format", "json", "--no-session-persistence",
        "--setting-sources", "", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
    ]

    /// Reads lines such as
    /// "Current week (Fable): 100% used · resets Dec 16 at 8pm (America/Los_Angeles)".
    public static func parse(_ data: Data, now: Date) throws -> ProviderUsage {
        guard let output = try? JSONDecoder().decode(Output.self, from: data), let text = output.result else {
            throw UsageError.unexpectedResponse("`claude -p /usage` printed something other than the expected JSON")
        }
        if output.is_error == true {
            let message = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "error"
            throw message.localizedCaseInsensitiveContains("rate limit")
                ? UsageError.rateLimited : UsageError.unexpectedResponse(message)
        }
        let windows = text.split(whereSeparator: \.isNewline).compactMap { window(from: String($0), now: now) }
        guard !windows.isEmpty else {
            throw UsageError.unexpectedResponse("no limits in Claude's /usage output; its format may have changed")
        }
        return ProviderUsage(windows: windows)
    }

    private static func window(from line: String, now: Date) -> UsageWindow? {
        let pattern = /^Current (?<period>[A-Za-z ]+?)(?: \((?<scope>[^)]+)\))?: (?<percent>\d+(?:\.\d+)?)% used(?<rest>.*)$/
        guard let match = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern),
              let percent = Double(match.percent) else { return nil }
        let period = String(match.period).lowercased()
        let scope = match.scope.map(String.init).flatMap { $0.lowercased() == "all models" ? nil : $0 }
        let reset = match.rest.components(separatedBy: " · ").first { $0.hasPrefix("resets ") }
            .map { String($0.dropFirst("resets ".count)) }
        return UsageWindow(
            id: "\(period):\(scope ?? "all")",
            label: scope.map { "\(periodLabel(period)) · \($0)" } ?? periodLabel(period),
            usedPercent: percent,
            resetsAt: reset.flatMap { resetDate($0, now: now) },
            blocksWholeTool: scope == nil
        )
    }

    private static func periodLabel(_ period: String) -> String {
        switch period {
        case "session": "5-hour"
        case "week": "Weekly"
        case "day": "Daily"
        case "month": "Monthly"
        default: period.capitalized
        }
    }

    /// Reads "Dec 16 at 8pm (America/Los_Angeles)", "3:30pm (Europe/London)"
    /// or "Dec 16": the next such moment, in the named zone (else the Mac's).
    static func resetDate(_ text: String, now: Date) -> Date? {
        guard let match = text.wholeMatch(of: /(?<when>.+?)(?: \((?<zone>[^)]+)\))?/) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = match.zone.flatMap { TimeZone(identifier: String($0)) } ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        let when = String(match.when).lowercased()

        for (format, hasDate) in [("MMM d 'at' h:mma", true), ("MMM d 'at' ha", true), ("MMM d", true),
                                  ("h:mma", false), ("ha", false)] {
            formatter.dateFormat = format
            guard let parsed = formatter.date(from: when) else { continue }
            let fields = calendar.dateComponents([.month, .day, .hour, .minute], from: parsed)
            var target = calendar.dateComponents([.year, .month, .day], from: now)
            target.hour = fields.hour
            target.minute = fields.minute
            if hasDate {
                target.month = fields.month
                target.day = fields.day
            }
            guard var date = calendar.date(from: target) else { return nil }
            // The next occurrence; a day's grace covers output that is a little stale.
            if hasDate, date < now.addingTimeInterval(-86_400) {
                date = calendar.date(byAdding: .year, value: 1, to: date) ?? date
            } else if !hasDate, date <= now {
                date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
            }
            return date
        }
        return nil
    }

    private struct Output: Decodable {
        let is_error: Bool?
        let result: String?
    }
}

/// Whether Claude Code is signed in, and on which plan, from `claude auth status --json`.
struct ClaudeLogin: Equatable {
    let loggedIn: Bool
    let plan: String?

    static func parse(_ data: Data) -> ClaudeLogin? {
        guard let status = try? JSONDecoder().decode(Status.self, from: data) else { return nil }
        return ClaudeLogin(loggedIn: status.loggedIn ?? false,
                           plan: planName(tier: status.planTier, subscription: status.subscriptionType))
    }

    /// "max_20x" → "Max 20x"; otherwise the subscription type, capitalised.
    private static func planName(tier: String?, subscription: String?) -> String? {
        if let tier, let match = tier.firstMatch(of: /max_(\d+x)/) {
            return "Max \(match.1)"
        }
        return subscription?.capitalized
    }

    private struct Status: Decodable {
        let loggedIn: Bool?
        let planTier: String?
        let subscriptionType: String?
    }
}

public struct ClaudeSource: UsageSource {
    public let provider = Provider.claude

    static let installHint = "Claude Code (`claude`) not found. Installed somewhere else? See the README."
    static let loginHint = "Not signed in. Run `claude` and log in."

    private let tools: ToolLocator
    private let runner: CommandRunner
    private let now: @Sendable () -> Date

    public init(tools: ToolLocator, runner: CommandRunner = ProcessRunner(),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.tools = tools
        self.runner = runner
        self.now = now
    }

    public func fetch() async throws -> ProviderUsage {
        guard let claude = await tools.locate("claude") else { throw UsageError.notInstalled(Self.installHint) }
        let environment = await tools.environment()

        let status = try await runner.run(Command(claude, ["auth", "status", "--json"], environment: environment, timeout: 30))
        guard let login = ClaudeLogin.parse(status.stdout) else {
            throw UsageError.commandFailed("claude auth status: \(status.firstErrorLine)")
        }
        guard login.loggedIn else { throw UsageError.notLoggedIn(Self.loginHint) }

        let result = try await runner.run(Command(claude, ClaudeUsage.usageArguments, environment: environment, timeout: 60))
        var usage = try ClaudeUsage.parse(result.stdout, now: now())
        usage.plan = login.plan
        return usage
    }
}
