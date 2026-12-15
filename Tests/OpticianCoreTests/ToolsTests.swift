import Foundation
import Testing
@testable import OpticianCore

struct ShellEnvironmentParsingTests {
    @Test func readsTheVariablesAfterTheMarker() {
        let output = "Welcome back!\nPATH=/ignored\n__OPTICIAN_ENV__\nHOME=/Users/me\nPATH=/opt/homebrew/bin:/usr/bin\nCODEX_HOME=/Users/me/.codex-work\n"
        #expect(ShellToolLocator.parse(output) == ["PATH": "/opt/homebrew/bin:/usr/bin", "CODEX_HOME": "/Users/me/.codex-work"])
    }

    @Test func returnsNothingWithoutTheMarker() {
        #expect(ShellToolLocator.parse("zsh: command not found\n").isEmpty)
    }
}

struct ShellToolLocatorTests {
    /// A shell that prints startup noise, then `env` with this PATH, and logs each time it's asked.
    func shell(path: String, extra: String = "", log: RunnerLog = RunnerLog()) -> FakeRunner {
        FakeRunner { command in
            log.record(command)
            return CommandResult(status: 0, stdout: Data("motd\n__OPTICIAN_ENV__\nPATH=\(path)\n\(extra)".utf8), stderr: Data())
        }
    }

    func locator(_ runner: FakeRunner, override: [String: String] = [:]) -> ShellToolLocator {
        ShellToolLocator(runner: runner, shell: URL(fileURLWithPath: "/bin/zsh"), base: ["HOME": "/Users/me", "PATH": "/usr/bin:/bin"],
                         override: { override[$0] })
    }

    @Test func findsAToolOnTheShellsPath() async throws {
        let bin = try temporaryDirectory()
        let codex = try fakeExecutable("codex", in: bin)
        #expect(await locator(shell(path: "/nowhere:\(bin.path)")).locate("codex") == codex)
    }

    @Test func returnsNilForAToolThatIsNowhere() async throws {
        #expect(await locator(shell(path: try temporaryDirectory().path)).locate("codex") == nil)
    }

    @Test func prefersTheConfiguredPath() async throws {
        let configured = try fakeExecutable("codex", in: try temporaryDirectory())
        let onPath = try temporaryDirectory()
        try fakeExecutable("codex", in: onPath)
        let found = await locator(shell(path: onPath.path), override: ["codex": configured.path]).locate("codex")
        #expect(found == configured)
    }

    @Test func ignoresAConfiguredPathThatIsNotExecutable() async throws {
        #expect(await locator(shell(path: "/usr/bin"), override: ["codex": "/nonexistent/codex"]).locate("codex") == nil)
    }

    @Test func asksTheShellOnceForConcurrentCallers() async throws {
        let log = RunnerLog()
        let tools = locator(shell(path: "/usr/bin", log: log))
        async let a = tools.locate("claude")
        async let b = tools.locate("codex")
        async let c = tools.environment()
        _ = await (a, b, c)
        #expect(log.commands.count == 1)
    }

    @Test func asksAnInteractiveLoginShell() async throws {
        // nvm and most PATH additions are set up in .zshrc, which only interactive shells read.
        let log = RunnerLog()
        _ = await locator(shell(path: "/usr/bin", log: log)).environment()
        #expect(log.commands.first?.arguments.prefix(2) == ["-i", "-l"])
    }

    @Test func runsToolsWithTheShellsPathAndConfigVariables() async throws {
        let environment = await locator(shell(path: "/opt/homebrew/bin", extra: "CLAUDE_CONFIG_DIR=/Users/me/.claude-work\n")).environment()
        #expect(environment["PATH"] == "/opt/homebrew/bin")
        #expect(environment["CLAUDE_CONFIG_DIR"] == "/Users/me/.claude-work")
        #expect(environment["HOME"] == "/Users/me")
    }

    @Test func fallsBackToCommonFoldersWhenTheShellFails() async throws {
        let failing = FakeRunner { _ in throw UsageError.commandFailed("zsh timed out after 15s") }
        let path = await locator(failing).environment()["PATH"] ?? ""
        #expect(path.contains("/opt/homebrew/bin") && path.contains("/.local/bin"))
    }
}
