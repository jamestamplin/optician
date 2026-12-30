import Foundation
import Testing
@testable import OpticianCore

@MainActor
struct RemoteAgentTests {
    let host = "build-mac"
    let selection = ToolSelection { $0 == .codex ? .menuBar : .panelOnly }

    @Test func requiresOptInForThisSpecificMacAndRespectsOff() async throws {
        let log = RunnerLog()
        let mac = try #require(RemoteMac(host: host, runner: FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: claudeSessions, stderr: Data())
        }))
        let store = AgentStore(sources: mac.agentSources, selection: mac.agentSelection(selection, enabledHost: nil))
        await store.refresh()
        store.setSelection(mac.agentSelection(selection, enabledHost: "other-mac"))
        await store.refresh()
        #expect(store.providers.isEmpty)
        #expect(log.commands.isEmpty)

        let claudeOnly = ToolSelection { $0 == .claude ? .panelOnly : .off }
        store.setSelection(mac.agentSelection(claudeOnly, enabledHost: host))
        await store.refresh()
        #expect(store.providers == [.claude])
        #expect(log.commands.count == 1)
        let command = try #require(log.commands.first)
        #expect(command.arguments.contains("-nT"))
        #expect(command.arguments.last?.contains("claude agents --json") == true)
        #expect(command.input == nil)
        let sessions = try #require(store.agents[.claude])
        #expect(sessions.map(\.status) == ["busy", "idle"])
        #expect(sessions.allSatisfy { $0.pid == nil && $0.cwd == nil })
        store.setSelection(mac.agentSelection(selection, enabledHost: nil))
        #expect(store.agents.isEmpty)
        #expect(store.updatedAt == nil)
    }

    @Test func keepsSSHInputOpenForCodexAndGroupsItsSubagents() async throws {
        let log = RunnerLog()
        let now = Int(Date.now.timeIntervalSince1970)
        let answer = Data("""
            {"id":2,"result":{"data":[{"id":"a","source":"exec","updatedAt":\(now)},{"id":"b","name":"Audit","parentThreadId":"a","updatedAt":\(now)}]}}

            """.utf8)
        let mac = try #require(RemoteMac(host: host, runner: FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: answer, stderr: Data())
        }))
        let codex = try #require(mac.agentSources.first { $0.provider == .codex })
        let jobs = try await codex.runningAgents()
        #expect(jobs.count == 1)
        #expect(jobs.first?.subagents == ["Audit"])
        let command = try #require(log.commands.first)
        #expect(command.executable.path == "/usr/bin/ssh")
        #expect(Array(command.arguments.dropLast().suffix(2)) == ["--", host])
        #expect(command.arguments.contains("-oStrictHostKeyChecking=yes"))
        #expect(command.arguments.contains("-oForwardAgent=no"))
        #expect(command.arguments.contains("-oBatchMode=yes"))
        #expect(command.arguments.contains("-T"))
        #expect(command.isComplete?(answer) == true)
        let input = String(decoding: command.input ?? Data(), as: UTF8.self)
        #expect(input.contains("thread/list"))
        #expect(input.contains("subAgentThreadSpawn"))
        #expect(!input.contains("account/"))
    }

    @Test func discardsUnreachableAgentsAndRecoversWithoutPublishingStderr() async throws {
        let log = RunnerLog()
        let mac = try #require(RemoteMac(host: host, runner: FakeRunner { command in
            log.record(command)
            return CommandResult(status: log.commands.count == 2 ? 255 : 0, stdout: claudeSessions,
                                 stderr: Data("private diagnostic".utf8))
        }))
        let store = AgentStore(sources: mac.agentSources, selection: ToolSelection { $0 == .claude ? .menuBar : .off })
        await store.refresh()
        #expect(store.total == 2)
        await store.refresh()
        #expect(store.total == 0)
        #expect(store.errors[.claude] == UsageError.commandFailed("SSH unavailable").localizedDescription)
        await store.refresh()
        #expect(store.total == 2)
        #expect(store.errors.isEmpty)
    }

    // Exercise the actual remote filters against canned CLI output. No network,
    // CLI login or local agent data is involved.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/jq")))
    func filtersPrivateFieldsOnTheSendingMac() async throws {
        let mac = try #require(RemoteMac(host: host, runner: FixtureShell()))
        let store = AgentStore(sources: mac.agentSources, selection: selection)
        await store.refresh()
        #expect(store.errors.isEmpty)
        #expect(store.providers == [.codex, .claude])
        #expect(store.agents[.codex] == [RunningAgent(id: "c", title: "Compile", status: "exec", subagents: ["Check"])])
        #expect(store.agents[.claude] == [
            RunningAgent(id: "a", title: "Notes", status: "busy"),
            RunningAgent(id: "b", title: "Claude Code · b")
        ])
    }

    private struct FixtureShell: CommandRunner {
        func run(_ command: Command) async throws -> CommandResult {
            let script = try #require(command.arguments.last)
            let now = Int(Date.now.timeIntervalSince1970)
            let fixtures = #"""
            claude() {
              echo '[{"sessionId":"a","name":"Notes","status":"busy","cwd":"private","pid":98765},{"sessionId":"b","name":""}]'
            }
            codex() {
              cat <<'REPLIES'
            {"id":1,"result":{"home":"private"}}
            {"method":"notice","params":"private"}
            {"id":2,"result":{"data":[
              {"id":"c","name":"Compile\nprivate","source":"exec","updatedAt":\#(now),"preview":"private"},
              {"id":"s","agentNickname":"Check","updatedAt":\#(now),"parentThreadId":"c","path":"private"},
              {"id":"old","name":"private","updatedAt":1}
            ]}}
            REPLIES
            }

            """#
            let local = Command(URL(fileURLWithPath: "/bin/sh"), ["-c", fixtures + script],
                                environment: ["PATH": "/usr/bin:/bin"], timeout: 5)
            let result = try await ProcessRunner().run(local)
            #expect(result.status == 0)
            let output = String(decoding: result.stdout, as: UTF8.self)
            #expect(!output.contains("private"))
            #expect(!output.contains("98765"))
            return result
        }
    }
}
