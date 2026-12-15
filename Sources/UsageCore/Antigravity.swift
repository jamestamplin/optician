import Foundation

/// Antigravity plan limits, read from `agy usage --json`. Antigravity limits
/// each model group separately, with a 5-hour and a weekly window per group.
public enum AntigravityUsage {
    public static func parse(_ data: Data) throws -> ProviderUsage {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw UsageError.unexpectedResponse("`agy usage --json` printed something other than the expected JSON")
        }
        guard response.status == "SUCCESS", let groups = response.command?.data?.groups else {
            let message = response.response?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UsageError.unexpectedResponse(message.flatMap { $0.isEmpty ? nil : $0 } ?? "status \(response.status ?? "missing")")
        }
        let windows = groups.flatMap { group in
            let groupName = shortGroupName(group.name ?? "Models")
            return (group.buckets ?? []).compactMap { bucket -> UsageWindow? in
                guard let remaining = bucket.remaining_fraction else { return nil }
                let label = "\(groupName) · \(periodLabel(bucket))"
                return UsageWindow(
                    id: bucket.id ?? label,
                    label: label,
                    usedPercent: (1 - remaining) * 100,
                    resetsAt: bucket.reset_time.flatMap(ISODate.parse),
                    blocksWholeTool: false
                )
            }
        }
        guard !windows.isEmpty else { throw UsageError.unexpectedResponse("no limits in `agy usage` output") }
        return ProviderUsage(windows: windows)
    }

    /// "Gemini Models" → "Gemini"; "Claude and GPT models" → "Claude & GPT".
    private static func shortGroupName(_ name: String) -> String {
        name.replacing(/(?i)\s+models$/, with: "").replacingOccurrences(of: " and ", with: " & ")
    }

    private static func periodLabel(_ bucket: Response.Bucket) -> String {
        switch bucket.window {
        case "5h": "5-hour"
        case "weekly": "Weekly"
        case "daily": "Daily"
        default: bucket.window ?? bucket.name ?? "Limit"
        }
    }

    private struct Response: Decodable {
        /// All optional, so one odd bucket or group is skipped rather than sinking the rest.
        struct Bucket: Decodable {
            let id: String?
            let name: String?
            let window: String?
            let remaining_fraction: Double?
            let reset_time: String?
        }

        struct Group: Decodable {
            let name: String?
            let buckets: [Bucket]?
        }

        struct Command: Decodable {
            struct Payload: Decodable { let groups: [Group] }
            let data: Payload?
        }

        let status: String?
        let response: String?
        let command: Command?
    }
}

public struct AntigravitySource: UsageSource {
    public let provider = Provider.antigravity

    static let installHint = "Antigravity CLI (`agy`) not found. Installed somewhere else? See the README."

    /// Settings key for where `agy` lives, when it's somewhere unusual.
    public static let pathSetting = "agyPath"

    /// Where to look for `agy`: the `agyPath` setting if set, then where the
    /// installer puts it. An app started from Finder doesn't get the shell's
    /// PATH, so it can't just search that.
    public static var defaultCandidates: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configured = UserDefaults.standard.string(forKey: pathSetting).map { URL(fileURLWithPath: $0) }
        return [configured].compactMap { $0 } + [
            home.appending(path: ".local/bin/agy"), URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ]
    }

    private let runner: CommandRunner
    private let candidates: [URL]

    public init(runner: CommandRunner = ProcessRunner(), candidates: [URL] = AntigravitySource.defaultCandidates) {
        self.runner = runner
        self.candidates = candidates
    }

    public func fetch() async throws -> ProviderUsage {
        guard let agy = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw UsageError.notInstalled(Self.installHint)
        }
        let result = try await runner.run(agy, arguments: ["usage", "--json"], timeout: 30)
        guard result.status == 0 else { throw UsageError.commandFailed(result.firstErrorLine) }
        return try AntigravityUsage.parse(result.stdout)
    }
}
