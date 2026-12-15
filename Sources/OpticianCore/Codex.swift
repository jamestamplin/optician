import Foundation

/// Codex plan limits, read from the ChatGPT backend the Codex CLI reports from.
public enum CodexUsage {
    public static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    public static func parse(_ data: Data, now: Date) throws -> ProviderUsage {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw UsageError.unexpectedResponse("Codex usage was not the expected JSON")
        }
        let named = [("primary", response.rate_limit?.primary_window), ("secondary", response.rate_limit?.secondary_window)]
        let windows = named.compactMap { id, window -> UsageWindow? in
            guard let window, let used = window.used_percent else { return nil }
            return UsageWindow(
                id: id,
                label: periodLabel(seconds: window.limit_window_seconds),
                usedPercent: used,
                resetsAt: window.reset_at.map { Date(timeIntervalSince1970: $0) }
                    ?? window.reset_after_seconds.map { now.addingTimeInterval($0) },
                blocksWholeTool: true
            )
        }
        guard !windows.isEmpty else { throw UsageError.unexpectedResponse("no limits in the Codex response") }
        let credits = response.credits
        let balance = credits?.has_credits == true && credits?.unlimited != true ? credits?.balance?.value : nil
        return ProviderUsage(plan: response.plan_type.map(planName), windows: windows, notes: notes(response),
                             creditBalance: balance)
    }

    private static func periodLabel(seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "Limit" }
        switch seconds {
        case 604_800: return "Weekly"
        case 86_400: return "Daily"
        case let s where s.isMultiple(of: 86_400): return "\(s / 86_400)-day"
        default: return "\(max(1, seconds / 3_600))-hour"
        }
    }

    private static func planName(_ plan: String) -> String {
        switch plan {
        case "promax": "Pro Max"
        default: plan.unsnaked.capitalized
        }
    }

    private static func notes(_ response: Response) -> [String] {
        var notes: [String] = []
        let credits = response.credits
        let hasCredits = credits?.has_credits == true || credits?.unlimited == true
        if response.rate_limit?.limit_reached == true {
            notes.append(hasCredits ? "Limit reached: running on credits" : "Limit reached")
        }
        if credits?.unlimited == true {
            notes.append("Credits: unlimited")
        } else if credits?.has_credits == true, let balance = credits?.balance?.value {
            let amount = balance.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US")))
            notes.append("Credits left: \(amount)")
        }
        return notes
    }

    /// The fields Optician reads, all optional so one odd field can't sink the rest.
    private struct Response: Decodable {
        struct Window: Decodable {
            let used_percent: Double?
            let limit_window_seconds: Int?
            let reset_after_seconds: Double?
            let reset_at: Double?
        }

        struct RateLimit: Decodable {
            let limit_reached: Bool?
            let primary_window: Window?
            let secondary_window: Window?
        }

        struct Credits: Decodable {
            let has_credits: Bool?
            let unlimited: Bool?
            let balance: LenientNumber?
        }

        let plan_type: String?
        let rate_limit: RateLimit?
        let credits: Credits?
    }
}

/// A number sent either as a JSON number or as a string ("4258.53"); nil if neither.
struct LenientNumber: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            value = number
        } else {
            value = (try? container.decode(String.self)).flatMap(Double.init)
        }
    }
}

public struct CodexSource: UsageSource {
    public let provider = Provider.codex

    static let loginHint = "Not signed in. Run `codex login`."
    static let apiKeyHint = "Codex is signed in with an API key, which has no plan limits."
    /// The Codex CLI renews its token when it runs; Optician never does.
    static let refreshHint = "Login token expired. Run `codex` once to renew it."

    private let authFile: URL
    private let http: HTTPTransport
    private let now: @Sendable () -> Date

    public init(
        authFile: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/auth.json"),
        http: HTTPTransport = URLSessionTransport(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.authFile = authFile
        self.http = http
        self.now = now
    }

    public func fetch() async throws -> ProviderUsage {
        guard let data = try? Data(contentsOf: authFile),
              let auth = try? JSONDecoder().decode(Auth.self, from: data) else {
            throw UsageError.notLoggedIn(Self.loginHint)
        }
        guard let tokens = auth.tokens else {
            throw UsageError.notLoggedIn(auth.OPENAI_API_KEY == nil ? Self.loginHint : Self.apiKeyHint)
        }
        var request = URLRequest.usageRequest(CodexUsage.endpoint, token: tokens.access_token)
        if let account = tokens.account_id {
            request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let (body, status) = try await http.send(request)
        switch status {
        case 200: return try CodexUsage.parse(body, now: now())
        case 401: throw UsageError.tokenExpired(Self.refreshHint)
        case 429: throw UsageError.rateLimited
        default: throw UsageError.http(status: status)
        }
    }

    private struct Auth: Decodable {
        struct Tokens: Decodable {
            let access_token: String
            let account_id: String?
        }

        let OPENAI_API_KEY: String?
        let tokens: Tokens?
    }
}
