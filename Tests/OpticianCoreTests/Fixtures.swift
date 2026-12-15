import Foundation

/// Output captured from the real CLIs on 2026-12-15, trimmed, with session ids
/// and account identifiers removed and the credit balance changed.
enum Fixtures {
    /// When `claudeUsage` was captured: 11:58 in Los Angeles.
    static let claudeCapturedAt = Date(timeIntervalSince1970: 1_797_364_680)

    /// `claude -p /usage --output-format json …`
    static let claudeUsage = Data(#"""
    {"is_error":false,"num_turns":0,"total_cost_usd":0,"subtype":"success","local_command":"usage","type":"result",
     "result":"You are currently using your subscription to power your Claude Code usage\n\nCurrent week (all models): 61% used · day 6 of 7 · resets Dec 16 at 8pm (America/Los_Angeles)\nCurrent week (Fable): 100% used · resets Dec 16 at 8pm (America/Los_Angeles)\n\nWhat's contributing to your usage?\nApproximate · sessions on this machine only · shares overlap\n\nLast 24h · 217 requests · 2 sessions\n  79%  Start fresh when you switch tasks · run /clear"}
    """#.utf8)

    /// `/usage` text in a result envelope, for trying line formats.
    static func claudeUsage(lines: [String], isError: Bool = false) -> Data {
        let result = lines.joined(separator: "\n")
        let envelope: [String: Any] = ["is_error": isError, "result": result, "type": "result"]
        return try! JSONSerialization.data(withJSONObject: envelope)
    }

    /// `claude auth status --json`, without the account's email and ids.
    static let claudeSignedIn = Data(#"""
    {"loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max", "planTier": "max_20x"}
    """#.utf8)

    static let claudeSignedOut = Data(#"{"loggedIn": false}"#.utf8)

    /// `codex app-server` stdout: the handshake's answer, a notification, then the rate limits.
    static let codexAnswer = Data(#"""
    {"id":1,"result":{"userAgent":"codex_cli_rs/0.177.4"}}
    {"method":"account/rateLimits/updated","params":{}}
    {"id":2,"result":{"rateLimits":{"planType":"promax","primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1797815767},"secondary":null,"credits":{"hasCredits":true,"unlimited":false,"balance":"1234.5000000000"},"rateLimitReachedType":"rate_limit_reached"},"rateLimitsByLimitId":null}}

    """#.utf8)

    static let codexTwoWindows = Data(#"""
    {"id":1,"result":{}}
    {"id":2,"result":{"rateLimits":{"planType":"plus","primary":{"usedPercent":23,"windowDurationMins":300,"resetsAt":1797362140},"secondary":{"usedPercent":41,"windowDurationMins":10080,"resetsAt":1797815767},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"}}}}

    """#.utf8)

    static func codexError(_ message: String) -> Data {
        Data(#"{"id":1,"result":{}}\#n{"id":2,"error":{"code":-32600,"message":"\#(message)"}}\#n"#.utf8)
    }

    /// `agy usage --json`, with the prose descriptions shortened.
    static let antigravityUsage = Data(#"""
    {"conversation_id": "", "status": "SUCCESS", "response": "…",
     "command": {"name": "usage", "data": {"description": "…", "groups": [
       {"name": "Gemini Models", "description": "…", "buckets": [
         {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
          "remaining_fraction": 0.1340697854757309, "reset_time": "2026-12-21T18:15:40Z"},
         {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h",
          "remaining_fraction": 0.6354700326919556, "reset_time": "2026-12-15T19:15:40Z"}]},
       {"name": "Claude and GPT models", "description": "…", "buckets": [
         {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
          "remaining_fraction": 0.9139108061790466, "reset_time": "2026-12-22T14:59:33Z"},
         {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h",
          "remaining_fraction": 0.8278217315673828, "reset_time": "2026-12-15T19:59:33Z"}]}
     ]}}}
    """#.utf8)

    static let antigravityFailure = Data(#"""
    {"conversation_id": "", "status": "ERROR", "response": "Not signed in. Run agy login."}
    """#.utf8)
}
