import AppKit
import OpticianCore

/// Asks the user's shell once where the tools are; all three sources share the answer.
let tools = ShellToolLocator()
let sources: [any UsageSource] = [ClaudeSource(tools: tools), CodexSource(tools: tools), AntigravitySource(tools: tools)]
let agentSources: [any AgentSource] = [ClaudeAgentSource(tools: tools), CodexAgentSource(tools: tools), AntigravityAgentSource()]

@MainActor
private func printAgents(_ store: AgentStore, on host: String?, reading: CPUReading?) {
    guard !store.providers.isEmpty else { return }
    print(host.map { "Agents on \($0)" } ?? "Agents running")
    for provider in store.providers {
        if let error = store.errors[provider] {
            print("  \(provider.displayName): \(error)")
            continue
        }
        let known = store.agents[provider] ?? []
        let agents = reading?.mergedAgents(for: provider, known: known) ?? known
        let providerCPU = reading?.byProvider[provider] ?? 0
        let cpuSuffix = providerCPU.rounded() >= 1 ? " (\(UsageFormat.percent(providerCPU)))" : ""
        print("  \(provider.displayName): \(agents.count)\(cpuSuffix)")
        for agent in agents {
            let status = agent.status.map { " (\($0))" } ?? ""
            let pct = reading?.percent(for: agent) ?? 0
            let agentCPU = pct.rounded() >= 1 ? "  \(UsageFormat.percent(pct))" : ""
            print("    \(agent.title)\(status)\(agentCPU)")
            agent.subagents.forEach { print("      ↳ \($0)") }
        }
    }
}

if CommandLine.arguments.contains("--print") {
    // Fetch once, print and exit: for checking the sources from a terminal.
    Task {
        let selection = Settings.selection
        let remote = RemoteCPUStore(host: Settings.remoteCPUHost)
        let remoteSample = Task { await remote?.refresh() }
        let usageSources = selection.ordered(sources, by: \.provider)
        let agents = AgentStore(sources: agentSources, selection: selection)
        let remoteAgents = Settings.remoteAgents(for: remote?.mac)
        let remoteAgentSample = Task { await remoteAgents?.refresh() }
        let sampler = DarwinCPUSampler()
        let baseline = sampler.sample()
        for source in usageSources {
            let result: Result<ProviderUsage, Error>
            do { result = .success(try await source.fetch()) } catch { result = .failure(error) }
            print(UsageFormat.report(source.provider, result, now: .now) + "\n")
        }
        await agents.refresh()
        // Let at least a short window pass if usage/agents finished quickly.
        try? await Task.sleep(for: .milliseconds(500))
        let reading: CPUReading? = baseline.flatMap { prev in
            sampler.sample().map { curr in
                CPUAttribution.compute(previous: prev, current: curr, agents: agents.agents, tracked: Set(selection.tracked))
            }
        }
        if let reading {
            let breakdown = reading.roundedBreakdown
            let load = String(format: "%.1f", reading.loadAverage)
            print("CPU  \(breakdown.total)%  (load \(load) / \(reading.coreCount) · agents \(breakdown.agents)% · other \(breakdown.other)%)")
            for consumer in reading.topOther.prefix(3) {
                print("  \(consumer.name)  \(UsageFormat.percent(consumer.percent))")
            }
            print("")
        }
        if let remote {
            await remoteSample.value
            print("CPU (\(remote.host))  \(remote.percent.map(UsageFormat.percent) ?? "SSH unavailable")\n")
        }
        let paired = remoteAgents?.providers.isEmpty == false
        printAgents(agents, on: paired ? "this Mac" : nil, reading: reading)
        if paired, let remote, let remoteAgents {
            await remoteAgentSample.value
            printAgents(remoteAgents, on: remote.host, reading: nil)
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
