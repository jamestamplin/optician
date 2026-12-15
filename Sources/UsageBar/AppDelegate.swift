import AppKit
import os
import SwiftUI
import UsageCore

/// Read with: /usr/bin/log show --predicate 'subsystem == "local.usagebar"' --info --debug --last 1h
let log = Logger(subsystem: "local.usagebar", category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opening the panel refreshes anything older than this.
    private static let freshEnough: TimeInterval = 60

    private let store: UsageStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let notifier = Notifier()
    private var titleTimer: Timer?

    init(sources: [any UsageSource]) {
        store = UsageStore(sources: sources)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchAgent.removeLegacyLoginItem()
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel(_:))

        let panel = NSHostingController(rootView: PanelView(store: store))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel
        popover.behavior = .transient

        store.onChange = { [weak self] in self?.updateTitle() }
        store.onAlert = { [weak self] in self?.notifier.post($0) }
        notifier.start()
        updateTitle()
        store.startPolling()

        // Usage goes stale with age alone when a refresh hangs, and nothing
        // else redraws the title then.
        titleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateTitle() }
        }
        titleTimer?.tolerance = 10
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    private func updateTitle() {
        let compact = UserDefaults.standard.bool(forKey: Settings.compactTitle)
        statusItem.button?.attributedTitle = MenuBarTitle.make(from: store, now: .now, compact: compact)
        statusItem.button?.toolTip = MenuBarTitle.tooltip(from: store)
    }

    /// The panel's Compact checkbox writes to UserDefaults.
    @objc private func settingsChanged() {
        updateTitle()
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
