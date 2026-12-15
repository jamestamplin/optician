import AppKit
import SwiftUI
import UsageCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Gentle enough for the usage APIs, frequent enough to glance at.
    private static let refreshInterval: TimeInterval = 5 * 60
    /// Opening the panel refreshes anything older than this.
    private static let freshEnough: TimeInterval = 60

    private let store: UsageStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var timer: Timer?

    init(sources: [any UsageSource]) {
        store = UsageStore(sources: sources)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel(_:))

        let panel = NSHostingController(rootView: PanelView(store: store))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel
        popover.behavior = .transient

        store.onChange = { [weak self] in self?.updateTitle() }
        updateTitle()
        refresh()

        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    private func refresh() {
        Task { await store.refresh() }
    }

    private func updateTitle() {
        statusItem.button?.attributedTitle = MenuBarTitle.make(from: store)
    }

    @objc private func didWake() {
        // The network is often still reconnecting right after wake.
        Task {
            try? await Task.sleep(for: .seconds(10))
            await store.refresh()
        }
    }

    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        if popover.isShown {
            log.debug("Closing panel")
            popover.performClose(sender)
            return
        }
        log.debug("Opening panel")
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        // An accessory app must be active for a click elsewhere to close the popover.
        NSApp.activate()
        Task { await store.refreshIfOlder(than: Self.freshEnough) }
    }
}
