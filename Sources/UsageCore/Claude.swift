import Foundation

/// Claude plan limits, read from the endpoint behind Claude Code's `/usage`.
public enum ClaudeUsage {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    public static func parse(_ data: Data) throws -> ProviderUsage {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw UsageError.unexpectedResponse("Claude usage was not the expected JSON")
        }
        let fromLimits = response.limits?.compactMap(window(from:)) ?? []
        let windows = fromLimits.isEmpty ? legacyWindows(response) : fromLimits
        guard !windows.isEmpty else { throw UsageError.unexpectedResponse("no limits in the Claude response") }
        return ProviderUsage(windows: windows, notes: notes(response))
    }

    /// The `limits` array names every limit, including caps on a single model.
    private static func window(from limit: Response.Limit) -> UsageWindow? {
        guard let percent = limit.percent_precise ?? limit.percent else { return nil }
        let model = limit.scope?.model?.display_name
        let period = periodLabel(limit.group ?? limit.kind)
        return UsageWindow(
            label: model.map { "\(period) · \($0)" } ?? period,
            usedPercent: percent,
            resetsAt: limit.resets_at.flatMap(ISODate.parse),
            blocksWholeTool: limit.scope == nil
        )
    }

    /// Responses without a `limits` array carry fixed, named windows instead.
    private static func legacyWindows(_ response: Response) -> [UsageWindow] {
        let named: [(Response.Window?, String, Bool)] = [
            (response.five_hour, "5-hour", true),
            (response.seven_day, "Weekly", true),
            (response.seven_day_opus, "Weekly · Opus", false),
            (response.seven_day_sonnet, "Weekly · Sonnet", false),
        ]
        return named.compactMap { window, label, blocks in
            guard let window, let percent = window.utilization else { return nil }
            return UsageWindow(label: label, usedPercent: percent,
                               resetsAt: window.resets_at.flatMap(ISODate.parse), blocksWholeTool: blocks)
        }
    }

    private static func periodLabel(_ group: String) -> String {
        switch group {
        case "five_hour", "session": "5-hour"
        case "weekly", "seven_day": "Weekly"
        case "daily": "Daily"
        case "monthly": "Monthly"
        default: group.unsnaked.capitalized
        }
    }

    private static func notes(_ response: Response) -> [String] {
        guard let extra = response.extra_usage else { return [] }
        if extra.is_enabled == true { return ["Extra usage on"] }
        return [extra.disabled_reason.map { "Extra usage off (\($0.unsnaked))" } ?? "Extra usage off"]
    }

    /// The fields UsageBar reads; the response carries many more.
    private struct Response: Decodable {
        struct Window: Decodable {
            let utilization: Double?
            let resets_at: String?
        }

        struct Limit: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable { let display_name: String? }
                let model: Model?
            }

            let kind: String
            let group: String?
            let percent: Double?
            let percent_precise: Double?
            let resets_at: String?
            let scope: Scope?
        }

        struct ExtraUsage: Decodable {
            let is_enabled: Bool?
            let disabled_reason: String?
        }

        let five_hour: Window?
        let seven_day: Window?
        let seven_day_opus: Window?
        let seven_day_sonnet: Window?
        let limits: [Limit]?
        let extra_usage: ExtraUsage?
    }
}

/// The OAuth login Claude Code keeps in the Keychain (or, off macOS, in a file).
public struct ClaudeCredentials: Equatable, Sendable {
    public var accessToken: String
    public var expiresAt: Date?
    public var plan: String?

    public static func parse(_ data: Data) throws -> ClaudeCredentials {
        let json = decodeHexIfNeeded(data)
        guard let stored = try? JSONDecoder().decode(Stored.self, from: json), let oauth = stored.claudeAiOauth else {
            throw UsageError.notLoggedIn(ClaudeSource.loginHint)
        }
        return ClaudeCredentials(
            accessToken: oauth.accessToken,
            expiresAt: oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) },
            plan: planName(tier: oauth.rateLimitTier, subscription: oauth.subscriptionType)
        )
    }

    /// "default_claude_max_20x" → "Max 20x"; otherwise the subscription type, capitalised.
    private static func planName(tier: String?, subscription: String?) -> String? {
        if let tier, let match = tier.firstMatch(of: /max_(\d+x)/) {
            return "Max \(match.1)"
        }
        return subscription?.capitalized
    }

    /// `security -w` prints an item as hex when it holds any non-ASCII byte.
    private static func decodeHexIfNeeded(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.hasPrefix("{"), text.count.isMultiple(of: 2), text.allSatisfy(\.isHexDigit) else { return data }
        var bytes = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            // isHexDigit also accepts full-width digits, which UInt8 rejects.
            guard let byte = UInt8(text[index..<next], radix: 16) else { return data }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    private struct Stored: Decodable {
        struct OAuth: Decodable {
            let accessToken: String
            let expiresAt: Double?
            let subscriptionType: String?
            let rateLimitTier: String?
        }

        let claudeAiOauth: OAuth?
    }
}

public struct ClaudeSource: UsageSource {
    public let provider = Provider.claude

    static let loginHint = "Not signed in. Run `claude` and log in."
    /// Claude Code renews the token whenever it runs. UsageBar never renews it
    /// itself: spending the refresh token here would log Claude Code out.
    static let refreshHint = "Login token expired. Run any `claude` command to renew it."
    static let keychainService = "Claude Code-credentials"

    private let runner: CommandRunner
    private let http: HTTPTransport
    private let credentialsFile: URL
    private let now: @Sendable () -> Date

    public init(
        runner: CommandRunner = ProcessRunner(),
        http: HTTPTransport = URLSessionTransport(),
        credentialsFile: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/.credentials.json"),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runner = runner
        self.http = http
        self.credentialsFile = credentialsFile
        self.now = now
    }

    public func fetch() async throws -> ProviderUsage {
        let credentials = try await loadCredentials()
        if let expiresAt = credentials.expiresAt, expiresAt <= now() {
            throw UsageError.tokenExpired(Self.refreshHint)
        }
        var request = URLRequest.usageRequest(ClaudeUsage.endpoint, token: credentials.accessToken)
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let (body, status) = try await http.send(request)
        switch status {
        case 200:
            var usage = try ClaudeUsage.parse(body)
            usage.plan = credentials.plan
            return usage
        case 401: throw UsageError.tokenExpired(Self.refreshHint)
        case 429: throw UsageError.rateLimited
        default: throw UsageError.http(status: status)
        }
    }

    /// Reads the Keychain through `/usr/bin/security`, which Claude Code itself
    /// uses to write the item, so macOS shows no access prompt.
    private func loadCredentials() async throws -> ClaudeCredentials {
        let security = URL(fileURLWithPath: "/usr/bin/security")
        let keychain = try? await runner.run(
            security, arguments: ["find-generic-password", "-s", Self.keychainService, "-w"], timeout: 10)
        if let keychain, keychain.status == 0, let credentials = try? ClaudeCredentials.parse(keychain.stdout) {
            return credentials
        }
        guard let file = try? Data(contentsOf: credentialsFile) else {
            throw UsageError.notLoggedIn(Self.loginHint)
        }
        return try ClaudeCredentials.parse(file)
    }
}
