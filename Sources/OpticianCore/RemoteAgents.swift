import Foundation

extension RemoteMac {
    /// CPU monitoring alone never opts a host into sharing agent names.
    public func agentSelection(_ selection: ToolSelection, enabledHost: String?) -> ToolSelection {
        enabledHost == host ? selection : ToolSelection { _ in .off }
    }

    public var agentSources: [any AgentSource] {
        [RemoteCodexAgents(mac: self), RemoteClaudeAgents(mac: self)]
    }

    /// Non-interactive SSH often starts without the tool directories on PATH.
    /// Filter responses on the other Mac before they cross the connection.
    private static let setup = #"""
    cd / || exit 1
    export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
    export PATH="$PATH:/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin:/Applications/Codex.app/Contents/Resources"
    command -v jq >/dev/null || exit 69
    """#

    /// A session title can contain line breaks or terminal control characters.
    fileprivate static let cleanTitle = #"""
    def title:
      (strings | split("\n")[0] | strings | gsub("[[:cntrl:]]"; "") | .[:200] | select(length > 0)) // null;
    """#

    fileprivate func agents(_ script: String, input: Data? = nil) async throws -> Data {
        let command = command(Self.setup + "\n" + script, input: input,
                              isComplete: input == nil ? nil : CodexAppServer.hasAnswer, timeout: 20)
        let result = try await runner.run(command)
        // Never put the remote shell's stderr in the panel.
        switch result.status {
        case 0: return result.stdout
        case 69: throw UsageError.commandFailed("Install jq on the other Mac")
        case 127: throw UsageError.commandFailed("Tool missing from the SSH path")
        case 255: throw UsageError.commandFailed("SSH unavailable")
        default: throw UsageError.commandFailed("Couldn’t read remote agents")
        }
    }
}

private struct RemoteCodexAgents: AgentSource {
    let provider = Provider.codex
    let mac: RemoteMac

    /// Only send recent thread metadata. Exclude previews, paths, history,
    /// server notifications and the rest of the app-server response.
    static let script = #"""
    command -v codex >/dev/null || exit 127
    codex app-server 2>/dev/null | jq -ce --unbuffered '
      \#(RemoteMac.cleanTitle)
      select(.id == \#(CodexAppServer.answerID)) |
      if .error then {id, error: {code: .error.code}}
      else {id, result: {data: [.result.data[] |
        select(.status.type == "active" or .updatedAt >= (now | floor) - \#(Int(CodexAgentSource.activeWithin))) |
        {id, name: (.name | title), agentNickname: (.agentNickname | title), parentThreadId, updatedAt,
         status: (if .status.type then {type: .status.type} else null end),
         source: (if .source == "exec" then "exec" else null end)}
      ]}} end'
    """#

    func runningAgents() async throws -> [RunningAgent] {
        try await CodexAgentSource.list(now: Date.init) { params in
            let input = CodexAppServer.request("thread/list", params: params)
            let data = try await mac.agents(Self.script, input: input)
            guard let answer = CodexAppServer.answer(in: data) else {
                throw UsageError.unexpectedResponse("Missing remote Codex thread list")
            }
            return answer
        }
    }
}

private struct RemoteClaudeAgents: AgentSource {
    let provider = Provider.claude
    let mac: RemoteMac

    static let script = #"""
    command -v claude >/dev/null || exit 127
    claude agents --json 2>/dev/null | jq -ce '
      \#(RemoteMac.cleanTitle)
      map({sessionId, name: (.name | title), status: (.status | title)})'
    """#

    private struct Session: Decodable {
        let sessionId: String
        let name: String?
        let status: String?
    }

    func runningAgents() async throws -> [RunningAgent] {
        let data = try await mac.agents(Self.script)
        guard let sessions = try? JSONDecoder().decode([Session].self, from: data) else {
            throw UsageError.unexpectedResponse("Missing remote Claude sessions")
        }
        return sessions.map {
            RunningAgent(id: $0.sessionId, title: $0.name ?? "Claude Code · \($0.sessionId.suffix(6))", status: $0.status)
        }
    }
}
