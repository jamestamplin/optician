import AppKit
import os
import SwiftUI
import OpticianCore

/// Read with: /usr/bin/log show --predicate 'subsystem == "local.optician" AND process == "Optician"' --last 1h
let log = Logger(subsystem: "local.optician", category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opening the panel refreshes anything older than this.
    private static let freshEnough: TimeInterval = 60

    private let store: UsageStore
    private let agents: AgentStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let notifier = Notifier()
    private var titleTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    init(sources: [any UsageSource], agentSources: [any AgentSource]) {
        store = UsageStore(sources: sources)
        agents = AgentStore(sources: agentSources)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // With no windows open, AppKit could otherwise decide the app is idle and quit it.
        ProcessInfo.processInfo.disableAutomaticTermination("Shows usage in the menu bar")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel(_:))

        let panel = NSHostingController(rootView: PanelView(store: store, agents: agents))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel
        popover.behavior = .transient

        store.onChange = { [weak self] in self?.updateTitle() }
        agents.onChange = { [weak self] in self?.updateTitle() }
        store.onAlert = { [weak self] in self?.notifier.post($0) }
        notifier.start()
        updateTitle()
        store.startPolling()
        agents.startPolling()

        // Usage goes stale with age alone when a refresh hangs, and nothing
        // else redraws the title then.
        titleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateTitle() }
        }
        titleTimer?.tolerance = 10

        // Delivered on the main queue: UserDefaults posts its notification on
        // whichever thread made the change, and this class lives on the main actor.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        })
        // The panel's Compact checkbox writes to UserDefaults.
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        })
    }

    private func updateTitle() {
        let compact = UserDefaults.standard.bool(forKey: Settings.compactTitle)
        statusItem.button?.attributedTitle = MenuBarTitle.make(from: store, now: .now, compact: compact)
        statusItem.button?.toolTip = MenuBarTitle.tooltip(from: store, agents: agents)
    }

    private func didWake() {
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
        Task { await store.refreshStale(olderThan: Self.freshEnough) }
        Task { await agents.refreshIfOlder(than: 15) }
    }
}
