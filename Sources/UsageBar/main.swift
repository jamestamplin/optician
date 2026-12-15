import AppKit
import UsageCore

let sources: [any UsageSource] = [ClaudeSource(), CodexSource(), AntigravitySource()]

if CommandLine.arguments.contains("--print") {
    // Fetch once, print and exit: for checking the sources from a terminal.
    Task {
        for source in sources {
            let result: Result<ProviderUsage, Error>
            do { result = .success(try await source.fetch()) } catch { result = .failure(error) }
            print(UsageFormat.report(source.provider, result, now: .now) + "\n")
        }
        exit(0)
    }
    dispatchMain()
}

let app = NSApplication.shared
let delegate = AppDelegate(sources: sources)
app.delegate = delegate
// A menu bar item only: no Dock icon, no app menu.
app.setActivationPolicy(.accessory)
app.run()
