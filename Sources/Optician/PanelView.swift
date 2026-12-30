import SwiftUI
import OpticianCore

/// The popover shown when the menu bar item is clicked.
struct PanelView: View {
    let store: UsageStore
    let agents: AgentStore
    let cpu: CPUStore
    var remote: RemoteCPUStore? = nil
    var remoteAgents: AgentStore? = nil
    // Keep expansion when showing more rows switches to the scrolling layout.
    @State private var expanded: Set<Provider> = []
    @State private var remoteExpanded: Set<Provider> = []

    var body: some View {
        // Keep the controls reachable even with two busy Macs on a small screen.
        VStack(spacing: 12) {
            ViewThatFits(in: .vertical) {
                readings.fixedSize(horizontal: false, vertical: true)
                ScrollView { readings }
            }
            .frame(maxHeight: max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 120))
            Divider()
            Footer(store: store, agents: agents, remote: remote, remoteAgents: remoteAgents)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.providers, id: \.self) { provider in
                ProviderSection(provider: provider, state: store.states[provider] ?? .init())
                Divider()
            }
            CPUSection(store: cpu)
            if let remote {
                Divider()
                RemoteCPUSection(store: remote)
            }
            if !agents.providers.isEmpty {
                Divider()
                let showRemote = remoteAgents?.providers.isEmpty == false
                AgentsSection(store: agents, host: showRemote ? "This Mac" : nil, reading: cpu.reading, expanded: $expanded)
                if showRemote, let remote, let remoteAgents {
                    Divider()
                    AgentsSection(store: remoteAgents, host: remote.host, reading: nil, expanded: $remoteExpanded)
                }
            }
        }
    }
}

private struct ProviderSection: View {
    let provider: Provider
    let state: UsageStore.State
    @AppStorage(Settings.toolColors) private var toolColors = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.displayName).font(.headline)
                    .foregroundStyle(toolColors ? Color(nsColor: provider.toolColor) : .primary)
                if let plan = state.usage?.plan {
                    Text(plan).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if state.isRefreshing { ProgressView().controlSize(.mini) }
            }
            if let usage = state.usage {
                ForEach(usage.windows, id: \.id) { window in
                    let severity = state.severity(of: window)
                    let color = toolColors && severity == .normal ? Color(nsColor: provider.toolColor) : severity.color
                    WindowRow(window: window, color: color, runOut: state.runOuts[window.id])
                }
                ForEach(usage.notes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let creditsRunOut = state.creditsRunOut {
                    PaceWarning(subject: "Credits run", date: creditsRunOut)
                }
            } else if state.error == nil {
                Text("Loading…").font(.caption).foregroundStyle(.secondary)
            }
            if let error = state.error {
                if state.isUnavailable {
                    // Not a fault, just a tool this Mac doesn't use (yet).
                    Text(error).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct WindowRow: View {
    let window: UsageWindow
    let color: Color
    /// When the window runs out at the current pace, if before it resets.
    let runOut: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.callout)
                Spacer()
                Text(UsageFormat.percent(window.usedPercent))
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(color)
            }
            HStack(spacing: 8) {
                Meter(fraction: window.usedPercent / 100, color: color)
                if let resetsAt = window.resetsAt {
                    // Re-render each minute so the countdown stays current while open.
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text("resets in \(UsageFormat.countdown(to: resetsAt, from: context.date))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 92, alignment: .trailing)
                }
            }
            if let runOut {
                PaceWarning(subject: "Runs", date: runOut)
            }
        }
    }
}

/// "Runs out in 4h 10m at this pace", counting down while the panel is open.
private struct PaceWarning: View {
    let subject: String
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            // A projection that has passed is stale until the next reading.
            if date > context.date {
                Label("\(subject) out in \(UsageFormat.countdown(to: date, from: context.date)) at this pace",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// Mac CPU load, split between AI agents and everything else, so you can see
/// at a glance when the computer is saturated and whether agents are why.
private struct CPUSection: View {
    static let shownOther = 3
    let store: CPUStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("CPU").font(.headline)
                if let reading = store.reading {
                    Text(String(format: "load %.1f / %d", reading.loadAverage, reading.coreCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let reading = store.reading {
                    Text(UsageFormat.percent(reading.totalPercent))
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(reading.severity.color)
                } else {
                    Text("Measuring…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let reading = store.reading {
                let breakdown = reading.roundedBreakdown
                StackedMeter(
                    primary: Double(breakdown.agents) / 100,
                    total: Double(breakdown.total) / 100,
                    color: reading.severity.color
                )
                HStack(spacing: 10) {
                    LegendDot(color: reading.severity.color, label: "Agents \(breakdown.agents)%")
                    LegendDot(color: reading.severity.color.opacity(0.35), label: "Other \(breakdown.other)%")
                    Spacer()
                    if reading.isSaturated {
                        Text("Saturated")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(reading.severity == .critical ? .red : .orange)
                    }
                }
                let other = Array(reading.topOther.prefix(Self.shownOther))
                if !other.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(other) { consumer in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(reading.severity.color.opacity(0.35))
                                    .frame(width: 6, height: 6)
                                Text(consumer.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(UsageFormat.percent(consumer.percent))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(agentCPUColor(consumer.percent))
                                    .frame(minWidth: 30, alignment: .trailing)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
                if let suggestion = store.suggestion {
                    Label(suggestion.text, systemImage: "lightbulb")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
    }
}

private struct RemoteCPUSection: View {
    let store: RemoteCPUStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let percent = store.percent
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("CPU").font(.headline)
                    Text(store.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if let percent {
                        Text(UsageFormat.percent(percent))
                            .font(.callout.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Severity(percent: percent).color)
                    } else {
                        Text(store.isRefreshing ? "Measuring…" : "SSH unavailable")
                            .font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                if let percent {
                    Meter(fraction: percent / 100, color: Severity(percent: percent).color)
                }
            }
        }
    }
}

private struct LegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private struct StackedMeter: View {
    let primary: Double
    let total: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let totalWidth = width * min(max(total, 0), 1)
            let primaryWidth = width * min(max(primary, 0), min(max(total, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if totalWidth > 0 {
                    Capsule().fill(color.opacity(0.35)).frame(width: totalWidth)
                }
                if primaryWidth > 0 {
                    Capsule().fill(color).frame(width: primaryWidth)
                }
            }
        }
        .frame(height: 6)
    }
}

/// How many agents are running, on what, and how much of the Mac's CPU each uses.
private struct AgentsSection: View {
    let store: AgentStore
    let host: String?
    /// Process IDs and CPU readings only describe agents on this Mac.
    let reading: CPUReading?
    @Binding var expanded: Set<Provider>

    private var totalCount: Int {
        reading?.totalAgents(providers: store.providers, known: store.agents) ?? store.total
    }

    private var summary: String {
        if store.updatedAt == nil { return "Looking…" }
        if !store.errors.isEmpty, totalCount == 0 { return "Unavailable" }
        let children = store.agents.values.flatMap { $0 }.reduce(0) { $0 + $1.subagents.count }
        return children == 0 ? "\(totalCount) running" : "\(totalCount) + \(children) sub-agent\(children == 1 ? "" : "s")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Agents").font(.headline)
                if let host {
                    Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(summary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            ForEach(store.providers, id: \.self) { provider in
                let known = store.agents[provider] ?? []
                let running = reading?.mergedAgents(for: provider, known: known) ?? known
                let providerCPU = reading?.byProvider[provider] ?? 0
                if !running.isEmpty || store.errors[provider] != nil {
                    ToolAgents(
                        provider: provider,
                        agents: running,
                        providerCPU: providerCPU,
                        reading: reading,
                        error: store.errors[provider],
                        expanded: $expanded
                    )
                }
            }
            if store.updatedAt != nil, totalCount == 0, store.errors.isEmpty {
                Text("None running").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ToolAgents: View {
    static let shown = 4
    let provider: Provider
    let agents: [RunningAgent]
    let providerCPU: Double
    let reading: CPUReading?
    let error: String?
    @Binding var expanded: Set<Provider>
    @AppStorage(Settings.toolColors) private var toolColors = false

    var body: some View {
        let showAll = expanded.contains(provider)
        let visible = showAll ? agents : Array(agents.prefix(Self.shown))
        let showCPUColumn = visible.contains { (reading?.percent(for: $0) ?? 0).rounded() >= 1 }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(provider.displayName).font(.callout)
                    .foregroundStyle(toolColors ? Color(nsColor: provider.toolColor) : .primary)
                Text("\(agents.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                if provider == .codex, !agents.isEmpty {
                    Text("recent").font(.caption2).foregroundStyle(.secondary)
                        .help("When live status is unavailable, Codex threads appear for three minutes after an update.")
                }
                Spacer()
                if providerCPU.rounded() >= 1 {
                    Text(UsageFormat.percent(providerCPU))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(agentCPUColor(providerCPU))
                }
            }
            ForEach(visible) { agent in
                AgentRow(agent: agent, cpuPercent: reading?.percent(for: agent) ?? 0, reserveCPUColumn: showCPUColumn)
            }
            if agents.count > Self.shown {
                Button(showAll ? "Show fewer" : "Show \(agents.count - Self.shown) more") {
                    if showAll { expanded.remove(provider) } else { expanded.insert(provider) }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AgentRow: View {
    let agent: RunningAgent
    let cpuPercent: Double
    let reserveCPUColumn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(agent.status == "idle" && cpuPercent.rounded() < 1 ? Color.secondary.opacity(0.5) : .green)
                    .frame(width: 6, height: 6)
                Text(agent.title).font(.caption).lineLimit(1).truncationMode(.tail).help(agent.title)
                Spacer(minLength: 4)
                if let status = agent.status {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }
                if cpuPercent.rounded() >= 1 {
                    Text(UsageFormat.percent(cpuPercent))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(agentCPUColor(cpuPercent))
                        .frame(minWidth: 30, alignment: .trailing)
                } else if reserveCPUColumn {
                    Color.clear.frame(width: 30, height: 1)
                }
            }
            ForEach(Array(agent.subagents.enumerated()), id: \.offset) { _, subagent in
                Text("↳ \(subagent)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(subagent)
                    .padding(.leading, 12)
            }
        }
    }
}

/// Highlights an individual agent or tool when it consumes a large share of the whole Mac.
private func agentCPUColor(_ percent: Double) -> Color {
    switch percent.rounded() {
    case 50...: .red
    case 25...: .orange
    default: .secondary
    }
}

private struct Meter: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 6)
    }
}

private struct ToolMenu: View {
    let provider: Provider
    @AppStorage private var placement: ToolSelection.Placement

    init(provider: Provider) {
        self.provider = provider
        _placement = AppStorage(wrappedValue: .menuBar, Settings.placementKey(provider))
    }

    var body: some View {
        Menu(provider.displayName) {
            Picker(provider.displayName, selection: $placement) {
                Text("Menu Bar").tag(ToolSelection.Placement.menuBar)
                Text("Panel Only").tag(ToolSelection.Placement.panelOnly)
                Text("Off").tag(ToolSelection.Placement.off)
            }
            .labelsHidden()
            .pickerStyle(.inline)
        }
    }
}

private struct Footer: View {
    let store: UsageStore
    let agents: AgentStore
    let remote: RemoteCPUStore?
    let remoteAgents: AgentStore?
    @AppStorage(Settings.compactTitle) private var compact = false
    @AppStorage(Settings.toolColors) private var toolColors = false
    @AppStorage(Settings.remoteAgentsHost) private var remoteAgentsHost = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(updatedText(now: context.date)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await store.refresh() }
                    Task { await agents.refresh() }
                    Task { await remote?.refresh() }
                    Task { await remoteAgents?.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(store.isRefreshing || (store.providers.isEmpty && remote == nil))
                .help("Refresh now")
                Toggle("Compact", isOn: $compact)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Numbers only in the menu bar; hover over it to see which is which")
                Menu {
                    ForEach(Provider.allCases, id: \.self) { ToolMenu(provider: $0) }
                    Divider()
                    Toggle("Tool Colors", isOn: $toolColors)
                    if let remote {
                        Toggle("Show Agents on \(remote.host)", isOn: Binding(
                            get: { remoteAgentsHost == remote.host },
                            set: { remoteAgentsHost = $0 ? remote.host : "" }
                        ))
                    }
                } label: {
                    Label("Tools", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose which tools to show")
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
    }

    private func updatedText(now: Date) -> String {
        if store.providers.isEmpty { return "CPU only" }
        guard let oldest = store.lastUpdated else { return store.isRefreshing ? "Updating…" : "Not updated yet" }
        if now.timeIntervalSince(oldest) < 60 { return "Updated just now" }
        return "Updated \(oldest.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))"
    }
}

extension Severity {
    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}
