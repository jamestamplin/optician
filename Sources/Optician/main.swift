import AppKit
import OpticianCore

/// Asks the user's shell once where the tools are; all three sources share the answer.
let tools = ShellToolLocator()
let sources: [any UsageSource] = [ClaudeSource(tools: tools), CodexSource(tools: tools), AntigravitySource(tools: tools)]
let agentSources: [any AgentSource] = [ClaudeAgentSource(tools: tools), CodexAgentSource(tools: tools), AntigravityAgentSource()]

if CommandLine.arguments.contains("--print") {
    // Fetch once, print and exit: for checking the sources from a terminal.
    Task {
        for source in sources {
            let result: Result<ProviderUsage, Error>
            do { result = .success(try await source.fetch()) } catch { result = .failure(error) }
            print(UsageFormat.report(source.provider, result, now: .now) + "\n")
        }
        print("Agents running")
        for source in agentSources {
            do {
                let agents = try await source.runningAgents()
                print("  \(source.provider.displayName): \(agents.count)")
                for agent in agents {
                    print("    \(agent.title)" + (agent.status.map { " (\($0))" } ?? ""))
                    agent.subagents.forEach { print("      ↳ \($0)") }
                }
            } catch {
                print("  \(source.provider.displayName): \(error.localizedDescription)")
            }
        }
        exit(0)
    }
    RunLoop.main.run()
}

if CommandLine.arguments.contains("--test-notification") {
    // Posts one sample alert, to check notifications reach the screen. Run the
    // installed copy: macOS grants notification permission per app bundle.
    Task { @MainActor in
        Notifier().post(UsageAlert(title: "Optician test", body: "Notifications work."))
        try? await Task.sleep(for: .seconds(2))
        exit(0)
    }
    RunLoop.main.run()
}

#if DEBUG
if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"), flag + 1 < CommandLine.arguments.count {
    let directory = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    Task { @MainActor in
        do { try await Snapshot.write(to: directory, sources: sources, agentSources: agentSources, demo: CommandLine.arguments.contains("--demo")) } catch { print("Snapshot failed: \(error)") }
        exit(0)
    }
    RunLoop.main.run()
}

if let flag = CommandLine.arguments.firstIndex(of: "--promo"), flag + 1 < CommandLine.arguments.count {
    let file = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    Task { @MainActor in
        do { try await Snapshot.writePromo(to: file) } catch { print("Promo failed: \(error)") }
        exit(0)
    }
    RunLoop.main.run()
}
#endif

guard LaunchAgent.shouldKeepRunning() else { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate(sources: sources, agentSources: agentSources)
app.delegate = delegate
// A menu bar item only: no Dock icon, no app menu.
app.setActivationPolicy(.accessory)
app.run()
