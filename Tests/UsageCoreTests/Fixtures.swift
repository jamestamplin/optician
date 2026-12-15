import Foundation

/// Responses captured from the real endpoints on 2026-12-15, trimmed and with
/// account identifiers removed.
enum Fixtures {
    static let claudeUsage = Data(#"""
    {
      "five_hour": null,
      "seven_day": {"utilization": 56.0, "resets_at": "2026-12-17T04:00:00.011157+00:00"},
      "seven_day_opus": null,
      "extra_usage": {"is_enabled": false, "used_credits": 0.0, "disabled_reason": "out_of_credits"},
      "limits": [
        {"kind": "weekly_all", "group": "weekly", "percent": 56, "severity": "normal",
         "resets_at": "2026-12-17T04:00:00.011157+00:00", "scope": null, "is_active": false,
         "percent_precise": 56.0},
        {"kind": "weekly_scoped", "group": "weekly", "percent": 100, "severity": "critical",
         "resets_at": "2026-12-17T04:00:00.011338+00:00",
         "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null},
         "is_active": true, "percent_precise": 100.0, "scope_key": "fable"}
      ]
    }
    """#.utf8)

    /// The older response shape, before the `limits` array existed.
    static let claudeUsageLegacy = Data(#"""
    {
      "five_hour": {"utilization": 12.5, "resets_at": "2026-12-15T19:15:40.5+00:00"},
      "seven_day": {"utilization": 40.0, "resets_at": "2026-12-17T04:00:00+00:00"},
      "seven_day_opus": {"utilization": 70.0, "resets_at": "2026-12-17T04:00:00+00:00"}
    }
    """#.utf8)

    static let claudeCredentials = Data(#"""
    {"mcpOAuth": {}, "claudeAiOauth": {"accessToken": "sk-ant-oat-test", "refreshToken": "rt",
     "expiresAt": 1797480000000, "subscriptionType": "max", "rateLimitTier": "default_claude_max_20x"}}
    """#.utf8)

    static let codexUsage = Data(#"""
    {
      "plan_type": "promax",
      "rate_limit": {
        "allowed": false,
        "limit_reached": true,
        "primary_window": {"used_percent": 100, "limit_window_seconds": 604800,
                           "reset_after_seconds": 456546, "reset_at": 1797815767},
        "secondary_window": null
      },
      "additional_rate_limits": null,
      "credits": {"has_credits": true, "unlimited": false, "balance": "4258.5290200000"}
    }
    """#.utf8)

    static let codexUsageTwoWindows = Data(#"""
    {
      "plan_type": "plus",
      "rate_limit": {
        "limit_reached": false,
        "primary_window": {"used_percent": 23, "limit_window_seconds": 18000, "reset_after_seconds": 600},
        "secondary_window": {"used_percent": 41, "limit_window_seconds": 604800, "reset_at": 1797815767}
      },
      "credits": {"has_credits": false, "unlimited": false, "balance": "0"}
    }
    """#.utf8)

    static let codexAuth = Data(#"""
    {"auth_mode": "chatgpt", "OPENAI_API_KEY": null,
     "tokens": {"id_token": "id", "access_token": "codex-token", "refresh_token": "rt", "account_id": "acct-123"}}
    """#.utf8)

    static let codexAuthAPIKey = Data(#"""
    {"auth_mode": "apikey", "OPENAI_API_KEY": "sk-test", "tokens": null}
    """#.utf8)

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
