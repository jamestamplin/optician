import AppKit

/// UsageBar runs as a launchd agent, installed by scripts/install.sh, which
/// starts it at login and restarts it after a crash but not after Quit.
enum LaunchAgent {
    static let label = "local.usagebar"

    /// launchd puts the job's label in the environment of the processes it
    /// starts; an app opened from Finder gets an "application.…" name instead.
    static var isRunningUnderLaunchd: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
    }

    /// Whether this process should carry on as UsageBar. There is never more
    /// than one copy: the agent's copy quits any opened by hand, and a copy
    /// opened by hand defers to one already running or hands over to the agent.
    @MainActor
    static func shouldKeepRunning() -> Bool {
        // A bare binary (`swift run`, .build/…/UsageBar) is a development run:
        // let it run alongside the installed copy rather than hand over to it.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? label)
            .filter { $0.processIdentifier != getpid() }
        if isRunningUnderLaunchd {
            others.forEach { $0.terminate() }
            return true
        }
        if !others.isEmpty {
            log.info("Another copy is running; exiting")
            return false
        }
        if startAgent() {
            log.info("Handed over to the launchd agent")
            return false
        }
        return true
    }

    /// Asks launchd to start the agent's copy; false when the agent isn't installed.
    private static func startAgent() -> Bool {
        let launchctl = Process()
        launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        launchctl.arguments = ["kickstart", "gui/\(getuid())/\(label)"]
        launchctl.standardOutput = FileHandle.nullDevice
        launchctl.standardError = FileHandle.nullDevice
        do { try launchctl.run() } catch { return false }
        launchctl.waitUntilExit()
        return launchctl.terminationStatus == 0
    }
}
