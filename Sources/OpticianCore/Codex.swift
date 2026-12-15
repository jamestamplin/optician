import Foundation

/// Codex plan limits, asked of Codex itself through `codex app-server`, so
/// Optician never touches Codex's login, wherever Codex keeps it.
public enum CodexUsage {
    /// The JSON-RPC handshake, then the request. Its answer has id 2.
    static let requests = Data("""
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"optician","title":"Optician","version":"1.0"}}}
        {"method":"initialized"}
        {"id":2,"method":"account/rateLimits/read"}

        """.utf8)
    static let answerID = 2

    /// Whether the output so far holds the answer: decides when to stop `codex app-server`.
    @Sendable static func hasAnswer(_ output: Data) -> Bool {
        answer(in: output) != nil
    }

    public static func parse(_ output: Data, now: Date) throws -> ProviderUsage {
        guard let answer = answer(in: output) else {
            throw UsageError.unexpectedResponse("`codex app-server` didn't answer the rate-limit request")
        }
        if let error = answer.error { throw mapped(error.message ?? "unknown error") }
        guard let limits = answer.result?.rateLimits else {
            throw UsageError.unexpectedResponse("no limits in Codex's answer")
        }

        let named = [("primary", limits.primary), ("secondary", limits.secondary)]
        let windows = named.compactMap { id, window -> UsageWindow? in
            guard let window, let used = window.usedPercent else { return nil }
            return UsageWindow(id: id, label: periodLabel(minutes: window.windowDurationMins), usedPercent: used,
                               resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: $0) }, blocksWholeTool: true)
        }
        guard !windows.isEmpty else { throw UsageError.unexpectedResponse("no limits in Codex's answer") }

        let credits = limits.credits
        let balance = credits?.hasCredits == true && credits?.unlimited != true ? credits?.balance?.value : nil
        let limitReached = limits.rateLimitReachedType != nil || windows.contains { $0.usedPercent >= 100 }
        return ProviderUsage(plan: limits.planType.flatMap(planName), windows: windows,
                             notes: notes(limitReached: limitReached, credits: credits), creditBalance: balance)
    }

    /// The answer to the request, from the complete lines of output so far.
    /// Codex may send notifications first; they have no id.
    private static func answer(in output: Data) -> Message? {
        let lines = output.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).dropLast()
        return lines.lazy
            .compactMap { try? JSONDecoder().decode(Message.self, from: Data($0)) }
            .first { $0.id == answerID }
    }

    private static func mapped(_ message: String) -> UsageError {
        let lowered = message.lowercased()
        if lowered.contains("expired") { return .tokenExpired(CodexSource.expiredHint) }
        if ["log in", "login", "logged in", "sign in", "auth", "credential"].contains(where: lowered.contains) {
            return .notLoggedIn(CodexSource.loginHint)
        }
        return .unexpectedResponse(message)
    }

    private static func periodLabel(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Limit" }
        switch minutes {
        case 10_080: return "Weekly"
        case 1_440: return "Daily"
        case let m where m.isMultiple(of: 1_440): return "\(m / 1_440)-day"
        default: return "\(max(1, minutes / 60))-hour"
        }
    }

    private static func planName(_ plan: String) -> String? {
        switch plan {
        case "unknown": nil
        case "promax": "Pro Max"
        case "prolite": "Pro Lite"
        default: plan.unsnaked.capitalized
        }
    }

    private static func notes(limitReached: Bool, credits: Message.Credits?) -> [String] {
        var notes: [String] = []
        let hasCredits = credits?.hasCredits == true || credits?.unlimited == true
        if limitReached {
            notes.append(hasCredits ? "Limit reached: running on credits" : "Limit reached")
        }
        if credits?.unlimited == true {
            notes.append("Credits: unlimited")
        } else if credits?.hasCredits == true, let balance = credits?.balance?.value {
            let amount = balance.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US")))
            notes.append("Credits left: \(amount)")
        }
        return notes
    }

    /// The parts of a JSON-RPC message Optician reads, all optional so one odd
    /// field can't sink the rest.
    private struct Message: Decodable {
        struct RPCError: Decodable {
            let message: String?
        }

        struct Answer: Decodable {
            let rateLimits: Snapshot?
        }

        struct Snapshot: Decodable {
            let primary: Window?
            let secondary: Window?
            let credits: Credits?
            let planType: String?
            let rateLimitReachedType: String?
        }

        struct Window: Decodable {
            let usedPercent: Double?
            let windowDurationMins: Int?
            let resetsAt: Double?
        }

        struct Credits: Decodable {
            let hasCredits: Bool?
            let unlimited: Bool?
            let balance: LenientNumber?
        }

        let id: Int?
        let result: Answer?
        let error: RPCError?
    }
}

/// A number sent either as a JSON number or as a string ("1234.50"); nil if neither.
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

    static let installHint = "Codex CLI (`codex`) not found. Installed somewhere else? See the README."
    static let loginHint = "Not signed in. Run `codex login`."
    static let expiredHint = "Codex's login has expired. Run `codex login`."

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
        guard let codex = await tools.locate("codex") else { throw UsageError.notInstalled(Self.installHint) }
        let command = Command(codex, ["app-server"], environment: await tools.environment(),
                              input: CodexUsage.requests, isComplete: CodexUsage.hasAnswer, timeout: 30)
        let result = try await runner.run(command)
        if !CodexUsage.hasAnswer(result.stdout), result.status != 0 {
            throw UsageError.commandFailed("codex app-server: \(result.firstErrorLine)")
        }
        return try CodexUsage.parse(result.stdout, now: now())
    }
}
