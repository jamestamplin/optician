#if DEBUG
import AppKit
import SwiftUI
import OpticianCore

/// Renders the menu bar title and the panel to PNGs, in light and dark mode,
/// without showing anything on screen. For checking layout during development:
/// `swift build && .build/debug/Optician --snapshot /tmp/optician [--demo]`
/// `--demo` swaps the real tools for canned readings that rise on every fetch
/// and fast-forwards the clock, so projections appear.
/// `--promo FILE` renders the README and announcement image from demo readings.
@MainActor
enum Snapshot {
    static func write(to directory: URL, sources: [any UsageSource], agentSources: [any AgentSource], demo: Bool) async throws {
        let (store, clock) = await loadedStore(sources: demo ? Demo.sources : sources, readings: demo ? 4 : 1)
        let agents = AgentStore(sources: demo ? Demo.agentSources : agentSources)
        await agents.refresh()

        for compact in [false, true] {
            let width = MenuBarTitle.make(from: store, now: clock, compact: compact).size().width
            print("\(compact ? "compact" : "full") title: \(Int(width.rounded()))pt wide")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let content = VStack(alignment: .trailing, spacing: 6) {
                TitlePreview(title: MenuBarTitle.make(from: store, now: clock, compact: false))
                TitlePreview(title: MenuBarTitle.make(from: store, now: clock, compact: true))
                PanelView(store: store, agents: agents)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(10)
            .background(Color(nsColor: .underPageBackgroundColor))

            try render(content, appearance: appearance, to: directory.appending(path: "panel-\(name).png"))
        }
    }

    static func writePromo(to file: URL) async throws {
        let (store, clock) = await loadedStore(sources: Demo.sources, readings: 4)
        let agents = AgentStore(sources: Demo.agentSources)
        await agents.refresh()
        let title = MenuBarTitle.make(from: store, now: clock, compact: false)
        try render(Promo(store: store, agents: agents, title: title), appearance: .darkAqua, to: file)
    }

    /// A store fed `readings` refreshes, ten minutes apart on a fast-forwarded clock.
    private static func loadedStore(sources: [any UsageSource], readings: Int) async -> (UsageStore, Date) {
        var clock = Date.now
        let store = UsageStore(sources: sources, now: { clock })
        for _ in 0..<readings {
            await store.refresh()
            clock.addTimeInterval(10 * 60)
        }
        return (store, clock)
    }

    private static func render(_ content: some View, appearance: NSAppearance.Name, to file: URL) throws {
        let view = NSHostingView(rootView: content)
        view.appearance = NSAppearance(named: appearance)
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bitmap.representation(using: .png, properties: [:])?.write(to: file)
        print(file.path)
    }
}

/// The README and announcement image: the menu bar and panel beside a short pitch.
private struct Promo: View {
    let store: UsageStore
    let agents: AgentStore
    let title: NSAttributedString

    var body: some View {
        VStack(spacing: 0) {
            MenuBarStrip(title: title)
            HStack(alignment: .top, spacing: 0) {
                Pitch()
                    .padding(.top, 150)
                    .padding(.leading, 64)
                Spacer(minLength: 40)
                PanelView(store: store, agents: agents)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                    .padding(.top, 6)
                    .padding(.trailing, MenuBarStrip.systemItemsWidth - 40)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 44)
        .frame(width: 1200)
        .background(
            LinearGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.11)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }
}

/// A menu bar with Optician's title just left of the usual system items.
private struct MenuBarStrip: View {
    static let systemItemsWidth: CGFloat = 240
    let title: NSAttributedString

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "applelogo")
            Spacer()
            // Sized from the text itself: the field under-reports its own width here.
            TitlePreview(title: title)
                .frame(width: ceil(title.size().width) + 6, height: 18)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
            HStack(spacing: 16) {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text("Tue 15 Dec  11:45")
            }
            .frame(width: Self.systemItemsWidth - 20, alignment: .trailing)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(height: 30)
        .background(.black.opacity(0.35))
    }
}

private struct Pitch: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "eyeglasses")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.orange, .pink], startPoint: .leading, endPoint: .trailing))
                Text("Optician")
                    .font(.system(size: 64, weight: .bold, design: .rounded))
            }
            Text("Keeps an eye on your AI plan limits.")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.top, 10)
            VStack(alignment: .leading, spacing: 18) {
                Feature(symbol: "menubar.rectangle", text: "Claude, Codex and Antigravity at a glance")
                Feature(symbol: "chart.line.uptrend.xyaxis", text: "Warns when you're on pace to run out")
                Feature(symbol: "bell.badge", text: "Notifies at 90%, on reset, and before credits run dry")
                Feature(symbol: "person.2", text: "Shows which agents are running, and on what")
                Feature(symbol: "lock.shield", text: "Asks each tool's own CLI: never touches a token")
            }
            .padding(.top, 44)
            Text("github.com/jamestamplin/optician")
                .font(.system(size: 16, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 56)
        }
        .foregroundStyle(.white)
        .frame(width: 520, alignment: .leading)
    }
}

private struct Feature: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 28)
            Text(text).font(.system(size: 19))
        }
    }
}

/// Canned readings modelled on real ones, rising with each fetch.
private enum Demo {
    actor Counter {
        private var count = 0
        func next() -> Double {
            defer { count += 1 }
            return Double(count)
        }
    }

    struct Source: UsageSource {
        let provider: Provider
        let counter = Counter()
        let usage: @Sendable (Double) -> ProviderUsage

        func fetch() async throws -> ProviderUsage {
            usage(await counter.next())
        }
    }

    static func window(_ label: String, _ percent: Double, days: Double, blocks: Bool = true) -> UsageWindow {
        UsageWindow(label: label, usedPercent: percent, resetsAt: .now.addingTimeInterval(days * 86_400),
                    blocksWholeTool: blocks)
    }

    struct Agents: AgentSource {
        let provider: Provider
        let agents: [RunningAgent]

        func runningAgents() async throws -> [RunningAgent] { agents }
    }

    static let agentSources: [any AgentSource] = [
        Agents(provider: .claude, agents: [
            RunningAgent(id: "c1", title: "Menu bar usage widget", status: "busy", subagents: ["Adversarial review"]),
            RunningAgent(id: "c2", title: "Billing service refactor", status: "busy"),
            RunningAgent(id: "c3", title: "Docs site redesign", status: "idle"),
        ]),
        Agents(provider: .codex, agents: [RunningAgent(id: "x1", title: "Grill me on the handoff doc")]),
        Agents(provider: .antigravity, agents: [RunningAgent(id: "a1", title: "voice-ux"), RunningAgent(id: "a2", title: "data-pipeline")]),
    ]

    static let sources: [any UsageSource] = [
        Source(provider: .claude) { step in
            ProviderUsage(plan: "Max 20x", windows: [
                window("Weekly", 52 + 2 * step, days: 1.4),
                window("Weekly · Fable", 100, days: 1.4, blocks: false),
            ])
        },
        Source(provider: .codex) { step in
            let balance = 4_000 - 130 * step
            return ProviderUsage(plan: "Pro Max", windows: [window("Weekly", 100, days: 5.2)],
                                 notes: ["Limit reached: running on credits",
                                         "Credits left: \(balance.formatted(.number.precision(.fractionLength(2))))"],
                                 creditBalance: balance)
        },
        Source(provider: .antigravity) { step in
            ProviderUsage(windows: [
                window("Gemini · Weekly", 86 + 0.6 * step, days: 5.9, blocks: false),
                window("Gemini · 5-hour", 30 + 5 * step, days: 0.1, blocks: false),
                window("Claude & GPT · Weekly", 9, days: 6.8, blocks: false),
            ])
        },
    ]
}

/// The status item's attributed title, drawn the way the menu bar draws it.
private struct TitlePreview: NSViewRepresentable {
    let title: NSAttributedString

    func makeNSView(context: Context) -> NSTextField {
        NSTextField(labelWithAttributedString: title)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.attributedStringValue = title
    }
}
#endif
