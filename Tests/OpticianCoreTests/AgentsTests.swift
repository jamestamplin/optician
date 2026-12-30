import Foundation
import Testing
@testable import OpticianCore

/// `claude agents --json`, with made-up ids and folders.
let claudeSessions = Data(#"""
[{"pid": 101, "cwd": "/Users/me/Code/app", "kind": "interactive", "name": "Menu bar usage widget", "sessionId": "s-1", "status": "busy"},
 {"pid": 102, "cwd": "/Users/me/Code/billing", "kind": "background", "sessionId": "s-2", "status": "idle"}]
"""#.utf8)

/// A Claude config folder holding one session's sub-agent records.
struct ClaudeConfig {
    let root: URL
    let subagents: URL

    init(session: String = "s-1") throws {
        root = try temporaryDirectory()
        subagents = root.appending(path: "projects/-Users-me-Code-app/\(session)/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
    }

    /// Adds a sub-agent whose transcript was last written `minutesAgo`.
    func add(_ id: String, description: String, finished: Bool, minutesAgo: Double = 0) throws {
        let meta = #"{"agentType":"general-purpose","description":"\#(description)","finished":\#(finished)}"#
        try Data(meta.utf8).write(to: subagents.appending(path: "agent-\(id).meta.json"))
        let transcript = subagents.appending(path: "agent-\(id).jsonl")
        try Data("{}\n".utf8).write(to: transcript)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-minutesAgo * 60)],
                                              ofItemAtPath: transcript.path)
    }
}

struct ClaudeAgentSourceTests {
    func source(config: ClaudeConfig? = nil, available: Set<String> = ["claude"], output: Data = claudeSessions) -> ClaudeAgentSource {
        let tools = FixedTools(available: available, extraEnvironment: config.map { ["CLAUDE_CONFIG_DIR": $0.root.path] } ?? [:])
        return ClaudeAgentSource(tools: tools, runner: FakeRunner.exiting(0, stdout: output))
    }

    @Test func listsEachActiveSessionByName() async throws {
        let agents = try await source(config: try ClaudeConfig()).runningAgents()
        #expect(agents.map(\.title) == ["Menu bar usage widget", "billing"])
    }

    @Test func titlesAnUnnamedSessionByItsFolder() async throws {
        #expect(try await source(config: try ClaudeConfig()).runningAgents()[1].title == "billing")
    }

    @Test func keepsEachSessionsStatus() async throws {
        let agents = try await source(config: try ClaudeConfig()).runningAgents()
        #expect(agents.map(\.status) == ["busy", "idle"])
        #expect(agents.map(\.pid) == [101, 102])
        #expect(agents.map(\.cwd) == ["/Users/me/Code/app", "/Users/me/Code/billing"])
    }

    @Test func listsSubagentsThatHaveNotFinished() async throws {
        let config = try ClaudeConfig()
        try config.add("a", description: "Adversarial review", finished: false)
        try config.add("b", description: "Already done", finished: true)
        #expect(try await source(config: config).runningAgents()[0].subagents == ["Adversarial review"])
    }

    @Test func leavesOutASubagentWhoseTranscriptWentQuiet() async throws {
        // Never marked finished, but silent for an hour: its session probably crashed.
        let config = try ClaudeConfig()
        try config.add("a", description: "Abandoned", finished: false, minutesAgo: 60)
        #expect(try await source(config: config).runningAgents()[0].subagents.isEmpty)
    }

    @Test func hasNoAgentsWhenClaudeIsNotInstalled() async throws {
        #expect(try await source(available: []).runningAgents().isEmpty)
    }

    @Test func reportsOutputThatIsNotJSON() async {
        await #expect(throws: UsageError.self) { try await source(output: Data("error".utf8)).runningAgents() }
    }
}

struct CodexAgentParsingTests {
    let now = Date(timeIntervalSince1970: 1_797_365_884)

    /// A `thread/list` answer with threads updated `secondsAgo`.
    func answer(_ threads: [(id: String, name: String?, preview: String, secondsAgo: Double, parent: String?)]) -> Data {
        let items = threads.map { t -> [String: Any] in
            var item: [String: Any] = ["id": t.id, "preview": t.preview, "updatedAt": now.timeIntervalSince1970 - t.secondsAgo]
            if let name = t.name { item["name"] = name }
            if let parent = t.parent { item["parentThreadId"] = parent }
            return item
        }
        return try! JSONSerialization.data(withJSONObject: ["id": 2, "result": ["data": items]])
    }

    @Test func countsThreadsUpdatedInTheLastFewMinutes() throws {
        let agents = try CodexAgentSource.parse(answer([
            ("t1", "Grill me on the handoff", "read this", 30, nil),
            ("t2", "Old thread", "who am I", 3_600, nil),
        ]), now: now)
        #expect(agents.map(\.title) == ["Grill me on the handoff"])
    }

    @Test func titlesAnUnnamedThreadByItsFirstLine() throws {
        let agents = try CodexAgentSource.parse(answer([("t1", nil, "Fix the flaky test\nIt fails on CI", 10, nil)]), now: now)
        #expect(agents.map(\.title) == ["Fix the flaky test"])
    }

    @Test func nestsARunningSubagentUnderItsParent() throws {
        let agents = try CodexAgentSource.parse(answer([
            ("t1", "Refactor", "…", 10, nil),
            ("t2", "Write tests", "…", 20, "t1"),
        ]), now: now)
        #expect(agents.count == 1)
        #expect(agents[0].subagents == ["Write tests"])
    }

    @Test func listsASubagentWhoseParentWentQuietOnItsOwn() throws {
        let agents = try CodexAgentSource.parse(answer([("t2", "Write tests", "…", 20, "t1")]), now: now)
        #expect(agents.map(\.title) == ["Write tests"])
        #expect(agents.first?.status == "sub-agent")
    }

    @Test func keepsNestedSubagentsAndLabelsBackgroundJobsWithoutExposingTheirPrompts() throws {
        let threads = Data(#"""
        {"id":2,"result":{"data":[
          {"id":"child","parentThreadId":"task-123456","agentNickname":"Scout","source":{"subAgent":{}},"updatedAt":100},
          {"id":"grandchild","parentThreadId":"child","name":"Review","updatedAt":98},
          {"id":"task-123456","source":"exec","preview":"Secret instructions","updatedAt":99}
        ]}}
        """#.utf8)
        let agents = try CodexAgentSource.parse(threads, now: Date(timeIntervalSince1970: 101))
        #expect(agents == [RunningAgent(id: "task-123456", title: "Background task · 123456",
                                        status: "exec", subagents: ["Scout", "Review"])])
    }

    @Test func usesRecencyOnlyWhenCodexDoesNotKnowTheRuntimeStatus() throws {
        let threads = Data(#"""
        {"id":2,"result":{"data":[
          {"id":"busy","status":{"type":"active"},"updatedAt":1},
          {"id":"app","status":{"type":"notLoaded"},"updatedAt":820},
          {"id":"quiet","status":{"type":"notLoaded"},"updatedAt":819},
          {"id":"done","status":{"type":"idle"},"updatedAt":999},
          {"id":"failed","status":{"type":"systemError"},"updatedAt":999}
        ]}}
        """#.utf8)
        #expect(try CodexAgentSource.parse(threads, now: Date(timeIntervalSince1970: 1000)).map(\.id) == ["busy", "app"])
    }

    @Test func treatsALoginErrorAsNotSignedIn() {
        let error = Data(#"{"id":2,"error":{"message":"Not logged in"}}"#.utf8)
        #expect(throws: UsageError.notLoggedIn(CodexSource.loginHint)) { try CodexAgentSource.parse(error, now: now) }
    }

    @Test func asksAppServerForTheThreadList() async throws {
        let log = RunnerLog()
        let runner = FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: Data(#"{"id":2,"result":{"data":[]}}"#.utf8 + [10]), stderr: Data())
        }
        _ = try await CodexAgentSource(tools: FixedTools(), runner: runner).runningAgents()
        let input = String(decoding: log.commands.first?.input ?? Data(), as: UTF8.self)
        #expect(input.contains("thread/list"))
        for kind in ["cli", "vscode", "appServer", "exec", "subAgent", "subAgentThreadSpawn"] {
            #expect(input.contains("\"\(kind)\""))
        }
    }

    @Test func retriesOnlyAnUnsupportedSourceFilter() async throws {
        let log = RunnerLog()
        let runner = FakeRunner { command in
            log.record(command)
            let answer = log.commands.count == 1
                ? #"{"id":2,"error":{"code":-32602,"message":"unknown variant"}}"#
                : #"{"id":2,"result":{"data":[]}}"#
            return CommandResult(status: 0, stdout: Data((answer + "\n").utf8), stderr: Data())
        }
        _ = try await CodexAgentSource(tools: FixedTools(), runner: runner).runningAgents()
        #expect(log.commands.count == 2)
        #expect(!String(decoding: log.commands.last?.input ?? Data(), as: UTF8.self).contains("sourceKinds"))

        let error = Data(#"{"id":2,"error":{"code":-32000,"message":"Not logged in"}}"#.utf8 + [10])
        let failed = FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: error, stderr: Data())
        }
        await #expect(throws: UsageError.notLoggedIn(CodexSource.loginHint)) {
            try await CodexAgentSource(tools: FixedTools(), runner: failed).runningAgents()
        }
        #expect(log.commands.count == 3)
    }
}

struct AntigravityAgentSourceTests {
    func agents(_ processes: [ProcessEntry]) async throws -> [RunningAgent] {
        try await AntigravityAgentSource(processes: { processes }).runningAgents()
    }

    @Test func titlesEachWorkerByTheFolderItWorksIn() async throws {
        let running = try await agents([
            ProcessEntry(pid: 10, parent: 1, executable: "/tmp/worker/antigravity", cwd: "/Users/me/Code/voice-ux"),
            ProcessEntry(pid: 11, parent: 1, executable: "/Users/me/.local/bin/agy", cwd: "/Users/me/Code/data-pipeline"),
        ])
        #expect(running.map(\.title) == ["voice-ux", "data-pipeline"])
        #expect(running.map(\.pid) == [10, 11])
        #expect(running.map(\.cwd) == ["/Users/me/Code/voice-ux", "/Users/me/Code/data-pipeline"])
    }

    @Test func leavesOutOpticiansOwnAgyCalls() async throws {
        // Optician runs `agy usage` itself every few minutes.
        let running = try await agents([ProcessEntry(pid: 12, parent: getpid(), executable: "/Users/me/.local/bin/agy", cwd: "/tmp")])
        #expect(running.isEmpty)
    }

    @Test func ignoresOtherProcesses() async throws {
        let running = try await agents([ProcessEntry(pid: 13, parent: 1, executable: "/Applications/Antigravity.app/Contents/MacOS/Antigravity", cwd: "/")])
        #expect(running.isEmpty)
    }
}

struct ProcessTableTests {
    @Test func seesThisProcessAndItsFolder() throws {
        let me = try #require(ProcessTable.snapshot().first { $0.pid == getpid() })
        #expect(!me.executable.isEmpty)
        #expect(me.cwd == FileManager.default.currentDirectoryPath)
    }
}

@MainActor
struct AgentStoreTests {
    struct Fixed: AgentSource {
        let provider: Provider
        let result: Result<[RunningAgent], UsageError>
        func runningAgents() async throws -> [RunningAgent] { try result.get() }
    }

    @Test func countsAgentsAcrossTools() async {
        let store = AgentStore(sources: [
            Fixed(provider: .claude, result: .success([RunningAgent(id: "1", title: "a"), RunningAgent(id: "2", title: "b")])),
            Fixed(provider: .codex, result: .success([RunningAgent(id: "3", title: "c")])),
        ])
        await store.refresh()
        #expect(store.total == 3)
    }

    @Test func reportsAFailingToolWithoutLosingTheOthers() async {
        let store = AgentStore(sources: [
            Fixed(provider: .claude, result: .success([RunningAgent(id: "1", title: "a")])),
            Fixed(provider: .codex, result: .failure(.commandFailed("codex crashed"))),
        ])
        await store.refresh()
        #expect(store.agents[.claude]?.count == 1)
        #expect(store.errors[.codex] == UsageError.commandFailed("codex crashed").localizedDescription)
    }
}
