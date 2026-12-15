import Foundation
@testable import OpticianCore

/// Runs no real processes: hands each command to a closure.
struct FakeRunner: CommandRunner {
    let handler: @Sendable (Command) throws -> CommandResult

    func run(_ command: Command) async throws -> CommandResult {
        try handler(command)
    }

    static func exiting(_ status: Int32, stdout: Data = Data(), stderr: String = "") -> FakeRunner {
        FakeRunner { _ in CommandResult(status: status, stdout: stdout, stderr: Data(stderr.utf8)) }
    }
}

/// Records every command a fake runner is asked to run.
final class RunnerLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Command] = []

    var commands: [Command] { lock.withLock { recorded } }

    func record(_ command: Command) {
        lock.withLock { recorded.append(command) }
    }
}

/// Finds the named tools at made-up paths, and no others.
struct FixedTools: ToolLocator {
    var available: Set<String> = ["claude", "codex", "agy"]
    var extraEnvironment: [String: String] = [:]

    func locate(_ name: String) async -> URL? {
        available.contains(name) ? URL(fileURLWithPath: "/fake/bin/\(name)") : nil
    }

    func environment() async -> [String: String] {
        extraEnvironment.merging(["PATH": "/fake/bin"]) { $1 }
    }
}

/// A fresh, empty temporary directory.
func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("optician-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// An executable file called `name` in `directory`.
@discardableResult
func fakeExecutable(_ name: String, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data("#!/bin/sh\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}
