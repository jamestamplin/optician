#if DEBUG
import AppKit
import SwiftUI
import UsageCore

/// Renders the menu bar title and the panel to PNGs, in light and dark mode,
/// without showing anything on screen. For checking layout during development:
/// `swift build && .build/debug/UsageBar --snapshot /tmp/usagebar`
@MainActor
enum Snapshot {
    static func write(to directory: URL, sources: [any UsageSource]) async throws {
        let store = UsageStore(sources: sources)
        await store.refresh()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let content = VStack(alignment: .trailing, spacing: 6) {
                TitlePreview(title: MenuBarTitle.make(from: store, now: .now))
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
