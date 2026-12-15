#if DEBUG
import AppKit
import SwiftUI
import OpticianCore

/// Renders the menu bar title and the panel to PNGs, in light and dark mode,
/// without showing anything on screen. For checking layout during development:
/// `swift build && .build/debug/Optician --snapshot /tmp/optician [--demo]`
/// `--demo` swaps the real tools for canned readings that rise on every fetch
/// and fast-forwards the clock, so projections appear.
@MainActor
enum Snapshot {
    static func write(to directory: URL, sources: [any UsageSource], demo: Bool) async throws {
        var clock = Date.now
        let store = UsageStore(sources: demo ? Demo.sources : sources, now: { clock })
        for _ in 0..<(demo ? 4 : 1) {
            await store.refresh()
            clock.addTimeInterval(10 * 60)
        }

        for compact in [false, true] {
            let width = MenuBarTitle.make(from: store, now: clock, compact: compact).size().width
            print("\(compact ? "compact" : "full") title: \(Int(width.rounded()))pt wide")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let content = VStack(alignment: .trailing, spacing: 6) {
                TitlePreview(title: MenuBarTitle.make(from: store, now: clock, compact: false))
                TitlePreview(title: MenuBarTitle.make(from: store, now: clock, compact: true))
                PanelView(store: store)
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(10)
            .background(Color(nsColor: .underPageBackgroundColor))

            let view = NSHostingView(rootView: content)
            view.appearance = NSAppearance(named: appearance)
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let file = directory.appending(path: "panel-\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: file)
            print(file.path)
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

    static let sources: [any UsageSource] = [
        Source(provider: .claude) { step in
            ProviderUsage(plan: "Max 20x", windows: [
                window("Weekly", 52 + 2 * step, days: 1.4),
                window("Weekly · Fable", 100, days: 1.4, blocks: false),
            ], notes: ["Extra usage off (out of credits)"])
        },
        Source(provider: .codex) { step in
            let balance = 4_000 - 130 * step
            return ProviderUsage(plan: "Pro Max", windows: [window("Weekly", 100, days: 5.2)],
                                 notes: ["Limit reached: running on credits", "Credits left: \(Int(balance))"],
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
