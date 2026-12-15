import SwiftUI
import OpticianCore

/// The popover shown when the menu bar item is clicked.
struct PanelView: View {
    let store: UsageStore
    let agents: AgentStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.providers, id: \.self) { provider in
                ProviderSection(provider: provider, state: store.states[provider] ?? .init())
                Divider()
            }
            AgentsSection(store: agents)
            Divider()
            Footer(store: store)
        }
        .padding(14)
        .frame(width: 330)
    }
}

private struct ProviderSection: View {
    let provider: Provider
    let state: UsageStore.State

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.displayName).font(.headline)
                if let plan = state.usage?.plan {
                    Text(plan).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if state.isRefreshing { ProgressView().controlSize(.mini) }
            }
            if let usage = state.usage {
                ForEach(usage.windows, id: \.id) { window in
                    WindowRow(window: window, severity: state.severity(of: window), runOut: state.runOuts[window.id])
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
    let severity: Severity
    /// When the window runs out at the current pace, if before it resets.
    let runOut: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.callout)
                Spacer()
                Text(UsageFormat.percent(window.usedPercent))
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(severity.color)
            }
            HStack(spacing: 8) {
                Meter(fraction: window.usedPercent / 100, color: severity.color)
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

/// How many agents are running, and on what.
private struct AgentsSection: View {
    let store: AgentStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Agents").font(.headline)
                Spacer()
                Text(store.updatedAt == nil ? "Looking…" : "\(store.total) running")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(store.providers, id: \.self) { provider in
                let running = store.agents[provider] ?? []
                if !running.isEmpty || store.errors[provider] != nil {
                    ToolAgents(provider: provider, agents: running, error: store.errors[provider])
                }
            }
            if store.updatedAt != nil, store.total == 0, store.errors.isEmpty {
                Text("None running").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ToolAgents: View {
    static let shown = 4
    let provider: Provider
    let agents: [RunningAgent]
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(provider.displayName).font(.callout)
                Text("\(agents.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            ForEach(agents.prefix(Self.shown)) { AgentRow(agent: $0) }
            if agents.count > Self.shown {
                Text("+\(agents.count - Self.shown) more").font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AgentRow: View {
    let agent: RunningAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(agent.status == "idle" ? Color.secondary.opacity(0.5) : .green)
                    .frame(width: 6, height: 6)
                Text(agent.title).font(.caption).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if let status = agent.status {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(agent.subagents.enumerated()), id: \.offset) { _, subagent in
                Text("↳ \(subagent)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 12)
            }
        }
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

private struct Footer: View {
    let store: UsageStore
    @AppStorage(Settings.compactTitle) private var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(updatedText(now: context.date)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)
                .help("Refresh now")
                Toggle("Compact", isOn: $compact)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Numbers only in the menu bar; hover over it to see which is which")
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
    }

    private func updatedText(now: Date) -> String {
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
