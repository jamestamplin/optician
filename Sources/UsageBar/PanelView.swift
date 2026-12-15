import ServiceManagement
import SwiftUI
import UsageCore

/// The popover shown when the menu bar item is clicked.
struct PanelView: View {
    let store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.providers, id: \.self) { provider in
                ProviderSection(provider: provider, state: store.states[provider] ?? .init())
                Divider()
            }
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
                ForEach(usage.windows, id: \.label) { WindowRow(window: $0) }
                ForEach(usage.notes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            } else if state.error == nil {
                Text("Loading…").font(.caption).foregroundStyle(.secondary)
            }
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct WindowRow: View {
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.callout)
                Spacer()
                Text(UsageFormat.percent(window.usedPercent))
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(window.severity.color)
            }
            HStack(spacing: 8) {
                Meter(fraction: window.usedPercent / 100, color: window.severity.color)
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
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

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
                Toggle("Open at login", isOn: $opensAtLogin)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: opensAtLogin) { _, enabled in setOpensAtLogin(enabled) }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            if let loginItemError {
                Text(loginItemError).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func updatedText(now: Date) -> String {
        guard let oldest = store.oldestUpdate else { return "Updating…" }
        if now.timeIntervalSince(oldest) < 60 { return "Updated just now" }
        return "Updated \(oldest.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))"
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "Couldn't change the login item: \(error.localizedDescription)"
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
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
