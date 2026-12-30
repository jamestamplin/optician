import Foundation
import Observation

/// An agent session running now.
public struct RunningAgent: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// What the tool says it's doing ("busy", "idle"), if it says.
    public var status: String?
    /// The titles of its sub-agents still running.
    public var subagents: [String]
    /// Process id, when the source knows it directly.
    public var pid: pid_t?
    /// Working directory, when known (used to match Codex threads to processes).
    public var cwd: String?

    public init(id: String, title: String, status: String? = nil, subagents: [String] = [],
                pid: pid_t? = nil, cwd: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.subagents = subagents
        self.pid = pid
        self.cwd = cwd
    }
}

/// Lists one tool's running agents. A tool that isn't installed has none.
public protocol AgentSource: Sendable {
    var provider: Provider { get }
    func runningAgents() async throws -> [RunningAgent]
}

/// Which agents are running, per tool, refreshed every minute: agents come and
/// go much faster than plan limits move.
@MainActor @Observable
public final class AgentStore {
    public static let interval: TimeInterval = 60

    public private(set) var agents: [Provider: [RunningAgent]] = [:]
    public private(set) var errors: [Provider: String] = [:]
    public private(set) var updatedAt: Date?
    public private(set) var providers: [Provider]
    private let sources: [any AgentSource]
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var poller: Task<Void, Never>?

    /// Called after every refresh, for the parts of the app outside SwiftUI.
    @ObservationIgnored public var onChange: (() -> Void)?

    public init(sources: [any AgentSource], selection: ToolSelection = ToolSelection()) {
        self.sources = sources
        providers = selection.ordered(sources, by: \.provider).map(\.provider)
    }

    public func setSelection(_ selection: ToolSelection) {
        let next = selection.ordered(sources, by: \.provider).map(\.provider)
        guard next != providers else { return }
        let previous = providers
        providers = next
        agents = agents.filter { providers.contains($0.key) }
        errors = errors.filter { providers.contains($0.key) }
        if providers.isEmpty { updatedAt = nil }
        if poller != nil, providers.contains(where: { !previous.contains($0) }) {
            Task { await refresh() }
        }
    }

    public var total: Int { agents.values.reduce(0) { $0 + $1.count } }

    public func startPolling() {
        guard poller == nil else { return }
        poller = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    public func refreshIfOlder(than age: TimeInterval) async {
        guard let updatedAt, Date.now.timeIntervalSince(updatedAt) < age else {
            await refresh()
            return
        }
    }

    public func refresh() async {
        guard !isRefreshing, !providers.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let results = await withTaskGroup(of: (Provider, Result<[RunningAgent], Error>).self) { group in
            for source in sources where providers.contains(source.provider) {
                group.addTask {
                    do { return (source.provider, .success(try await source.runningAgents())) } catch { return (source.provider, .failure(error)) }
                }
            }
            var results: [Provider: Result<[RunningAgent], Error>] = [:]
            for await (provider, result) in group { results[provider] = result }
            return results
        }
        for (provider, result) in results where providers.contains(provider) {
            switch result {
            case .success(let running):
                agents[provider] = running
                errors[provider] = nil
            case .failure(let error):
                agents[provider] = nil
                errors[provider] = error.localizedDescription
            }
        }
        guard !providers.isEmpty else { return }
        updatedAt = .now
        onChange?()
    }
}

// MARK: - Claude

/// Claude Code's active sessions, from `claude agents --json`, and their
/// unfinished sub-agents, from the metadata Claude Code keeps for each one.
public struct ClaudeAgentSource: AgentSource {
    public let provider = Provider.claude
    /// A sub-agent whose transcript hasn't changed for this long has stopped,
    /// even if its metadata never got marked finished (its session crashed, say).
    static let subagentQuietLimit: TimeInterval = 15 * 60

    private let tools: ToolLocator
    private let runner: CommandRunner
    private let now: @Sendable () -> Date

    public init(tools: ToolLocator, runner: CommandRunner = ProcessRunner(), now: @escaping @Sendable () -> Date = Date.init) {
        self.tools = tools
        self.runner = runner
        self.now = now
    }

    public func runningAgents() async throws -> [RunningAgent] {
        guard let claude = await tools.locate("claude") else { return [] }
        let environment = await tools.environment()
        let result = try await runner.run(Command(claude, ["agents", "--json"], environment: environment, timeout: 20))
        guard let sessions = try? JSONDecoder().decode([Session].self, from: result.stdout) else {
            throw UsageError.commandFailed("claude agents: \(result.firstErrorLine)")
        }
        let config = environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
        let projects = config.appending(path: "projects")
        return sessions.map { session in
            RunningAgent(
                id: session.sessionId,
                title: session.name ?? session.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude Code",
                status: session.status,
                subagents: Self.runningSubagents(of: session.sessionId, in: projects, now: now()),
                pid: session.pid,
                cwd: session.cwd
            )
        }
    }

    /// Descriptions of a session's sub-agents not marked finished whose
    /// transcripts are still being written.
    static func runningSubagents(of sessionID: String, in projects: URL, now: Date) -> [String] {
        let files = FileManager.default
        guard let projectFolders = try? files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return [] }
        let folder = projectFolders.lazy.map { $0.appending(path: "\(sessionID)/subagents") }
            .first { files.fileExists(atPath: $0.path) }
        guard let folder, let names = try? files.contentsOfDirectory(atPath: folder.path) else { return [] }

        return names.filter { $0.hasSuffix(".meta.json") }.sorted().compactMap { name in
            let meta = folder.appending(path: name)
            guard let data = try? Data(contentsOf: meta),
                  let info = try? JSONDecoder().decode(SubagentMeta.self, from: data),
                  info.finished != true else { return nil }
            let transcript = folder.appending(path: name.replacingOccurrences(of: ".meta.json", with: ".jsonl"))
            let written = (try? files.attributesOfItem(atPath: transcript.path)[.modificationDate]) as? Date
            guard let written, now.timeIntervalSince(written) < subagentQuietLimit else { return nil }
            return info.description ?? info.agentType ?? "Sub-agent"
        }
    }

    private struct Session: Decodable {
        let sessionId: String
        let name: String?
        let status: String?
        let cwd: String?
        let pid: pid_t?
    }

    private struct SubagentMeta: Decodable {
        let description: String?
        let agentType: String?
        let finished: Bool?
    }
}

// MARK: - Codex

/// A separate app-server usually reports the app's threads as "notLoaded".
/// Use recent activity for those, but prefer a known runtime status.
public struct CodexAgentSource: AgentSource {
    public let provider = Provider.codex
    static let activeWithin: TimeInterval = 3 * 60

    private let tools: ToolLocator
    private let runner: CommandRunner
    private let now: @Sendable () -> Date

    public init(tools: ToolLocator, runner: CommandRunner = ProcessRunner(), now: @escaping @Sendable () -> Date = Date.init) {
        self.tools = tools
        self.runner = runner
        self.now = now
    }

    public func runningAgents() async throws -> [RunningAgent] {
        guard let codex = await tools.locate("codex") else { return [] }
        let environment = await tools.environment()
        return try await Self.list(now: now) { params in
            let command = CodexAppServer.command(codex, "thread/list", params: params, environment: environment)
            return try await CodexAppServer.ask(runner, command)
        }
    }

    /// Omitting sourceKinds asks for interactive threads only. Older versions
    /// can reject a new kind as invalid params, so retry just that error once.
    static func list(now: @Sendable () -> Date, fetch: (String) async throws -> Data) async throws -> [RunningAgent] {
        let params = #"""
        {"limit":50,"sortKey":"updated_at","sourceKinds":["cli","vscode","appServer","exec","subAgent","subAgentReview","subAgentCompact","subAgentThreadSpawn","subAgentOther"]}
        """#
        var answer = try await fetch(params)
        if (try? JSONDecoder().decode(ErrorEnvelope.self, from: answer))?.error.code == -32602 {
            answer = try await fetch(#"{"limit":50,"sortKey":"updated_at"}"#)
        }
        return try parse(answer, now: now())
    }

    /// Keep descendants together even when a sub-agent spawns another one.
    static func parse(_ answer: Data, now: Date) throws -> [RunningAgent] {
        guard let message = try? JSONDecoder().decode(Message.self, from: answer) else {
            throw UsageError.unexpectedResponse("Codex's thread list was not the expected JSON")
        }
        if let error = message.error { throw CodexUsage.mapped(error.message ?? "unknown error") }
        guard let threads = message.result?.data else {
            throw UsageError.unexpectedResponse("Missing Codex thread list")
        }
        let recent = threads.filter { thread in
            switch thread.status?.type {
            case "active": true
            case "idle", "systemError": false
            default: now.timeIntervalSince1970 - thread.updatedAt <= activeWithin
            }
        }
        let recentIDs = Set(recent.map(\.id))
        let children = Dictionary(grouping: recent, by: \.parentThreadId)
        var seen: Set<String> = []
        func descendants(of id: String) -> [String] {
            guard seen.insert(id).inserted else { return [] }
            return (children[id] ?? []).flatMap { [$0.title] + descendants(of: $0.id) }
        }
        // A sub-agent whose parent isn't listed stands on its own.
        let tops = recent.filter { $0.parentThreadId.map { !recentIDs.contains($0) } ?? true }
        return tops.map { thread in
            RunningAgent(id: thread.id, title: thread.title, status: thread.label,
                         subagents: descendants(of: thread.id), cwd: thread.cwd)
        }
    }

    private struct ErrorEnvelope: Decodable {
        struct RPCError: Decodable { let code: Int }
        let error: RPCError
    }

    private struct Message: Decodable {
        struct RPCError: Decodable { let message: String? }
        struct Page: Decodable { let data: [Thread]? }
        let result: Page?
        let error: RPCError?
    }

    private struct Thread: Decodable {
        struct Status: Decodable { let type: String }
        /// Source is a string for exec and an object for spawned threads.
        struct Source: Decodable {
            let isExec: Bool
            init(from decoder: Decoder) throws {
                isExec = (try? decoder.singleValueContainer().decode(String.self)) == "exec"
            }
        }

        let id: String
        let source: Source?
        let status: Status?
        let name: String?
        let preview: String?
        let updatedAt: TimeInterval
        let parentThreadId: String?
        let agentNickname: String?
        let cwd: String?

        var label: String? {
            if source?.isExec == true { return "exec" }
            return parentThreadId == nil ? nil : "sub-agent"
        }

        /// Its name, else the first line of its first message.
        var title: String {
            if let name, !name.isEmpty { return name }
            if let agentNickname, !agentNickname.isEmpty { return agentNickname }
            // Background jobs often start with a long, private instruction.
            if source?.isExec == true { return "Background task · \(id.suffix(6))" }
            if parentThreadId != nil { return "Sub-agent · \(id.suffix(6))" }
            let firstLine = (preview ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return firstLine.isEmpty ? "Codex thread" : firstLine
        }
    }
}

// MARK: - Antigravity

/// Running Antigravity CLI processes (`agy`, and workers named `antigravity`),
/// each titled by the folder it works in. Read from the process table, so no
/// command runs.
public struct AntigravityAgentSource: AgentSource {
    public let provider = Provider.antigravity
    static let names: Set = ["agy", "antigravity"]

    private let processes: @Sendable () -> [ProcessEntry]

    public init(processes: @escaping @Sendable () -> [ProcessEntry] = ProcessTable.snapshot) {
        self.processes = processes
    }

    public func runningAgents() async throws -> [RunningAgent] {
        let ownPID = getpid()
        return processes()
            .filter { Self.names.contains(URL(fileURLWithPath: $0.executable).lastPathComponent) && $0.parent != ownPID }
            .sorted { $0.pid < $1.pid }
            .map { RunningAgent(id: "\($0.pid)", title: $0.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "agy",
                                pid: $0.pid, cwd: $0.cwd) }
    }
}

/// One process, as `ProcessTable` sees it.
public struct ProcessEntry: Equatable, Sendable {
    public var pid: pid_t
    public var parent: pid_t
    public var executable: String
    /// Its working directory, when the system shares it (always for the user's own processes).
    public var cwd: String?

    public init(pid: pid_t, parent: pid_t, executable: String, cwd: String?) {
        self.pid = pid
        self.parent = parent
        self.executable = executable
        self.cwd = cwd
    }
}

public enum ProcessTable {
    /// Every process this user may inspect, from libproc.
    public static func snapshot() -> [ProcessEntry] {
        var pids = [pid_t](repeating: 0, count: 8_192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(0, count)).compactMap { pid in
            guard pid > 0 else { return nil }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }

            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let parent = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize ? pid_t(bsd.pbi_ppid) : 0

            var vnode = proc_vnodepathinfo()
            let vnodeSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            let cwd: String? = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSize) == vnodeSize
                ? withUnsafeBytes(of: vnode.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                : nil

            return ProcessEntry(pid: pid, parent: parent, executable: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self),
                                cwd: cwd?.isEmpty == false ? cwd : nil)
        }
    }
}
