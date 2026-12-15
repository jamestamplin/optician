import Foundation

/// A command to run, and how.
public struct Command: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// Replaces the child's environment when set.
    public var environment: [String: String]?
    /// Written to stdin, which then stays open until `isComplete` accepts the
    /// output so far, or the child exits. Some tools (`codex app-server`) quit
    /// at end of input before answering.
    public var input: Data?
    /// Decides from the output so far that the answer is in; the child is
    /// then asked to stop.
    public var isComplete: (@Sendable (Data) -> Bool)?
    public var timeout: TimeInterval

    public init(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil,
                input: Data? = nil, isComplete: (@Sendable (Data) -> Bool)? = nil, timeout: TimeInterval) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.input = input
        self.isComplete = isComplete
        self.timeout = timeout
    }
}

public struct CommandResult: Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    /// The first line of stderr, for error messages.
    var firstErrorLine: String {
        String(decoding: stderr, as: UTF8.self)
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? "exit status \(status)"
    }
}

public protocol CommandRunner: Sendable {
    func run(_ command: Command) async throws -> CommandResult
}

public struct ProcessRunner: CommandRunner {
    public init() {}

    public func run(_ command: Command) async throws -> CommandResult {
        let job = ProcessJob(command)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result(catching: job.runToCompletion))
            }
        }
    }
}

/// One child process, run to completion on a background thread. The timeout
/// is a hard limit: a child that ignores SIGTERM gets SIGKILL, and a
/// background process it leaves holding the pipes can't keep the read open.
private final class ProcessJob: @unchecked Sendable {
    /// After the timeout, or after stdin closes on a complete answer, how
    /// long the child gets to exit before SIGTERM, and then SIGKILL.
    static let exitGrace: TimeInterval = 2
    /// After the child exits, how long to wait for its pipes to close. A
    /// process it started in the background can hold them open indefinitely.
    static let drainGrace: TimeInterval = 1
    /// Writing to a child that has already exited raises SIGPIPE, which would
    /// kill this process; the write's error is enough.
    private static let ignoreSIGPIPE: Void = { signal(SIGPIPE, SIG_IGN) }()

    private let command: Command
    private let process = Process()
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var answered = false

    init(_ command: Command) {
        self.command = command
        process.executableURL = command.executable
        process.arguments = command.arguments
        if let environment = command.environment { process.environment = environment }
        // A scratch directory, so tools that look at their working directory find nothing of ours.
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
    }

    func runToCompletion() throws -> CommandResult {
        Self.ignoreSIGPIPE
        let stdout = Pipe(), stderr = Pipe()
        let stdin = command.input == nil ? nil : Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin ?? FileHandle.nullDevice

        // `settled` wakes on exit or on a complete answer; `exited` on exit only.
        let settled = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        let stdoutClosed = collect(stdout) { [self] chunk in
            let complete = lock.withLock {
                stdoutData.append(chunk)
                guard !answered, let isComplete = command.isComplete, isComplete(stdoutData) else { return false }
                answered = true
                return true
            }
            if complete { settled.signal() }
        }
        let stderrClosed = collect(stderr) { [self] chunk in lock.withLock { stderrData.append(chunk) } }
        process.terminationHandler = { _ in
            exited.signal()
            settled.signal()
        }
        try process.run()
        if let input = command.input {
            try? stdin?.fileHandleForWriting.write(contentsOf: input)
        }

        let timedOut = settled.wait(timeout: .now() + command.timeout) == .timedOut
        // Closing stdin lets a tool waiting for more input finish on its own.
        try? stdin?.fileHandleForWriting.close()
        if exited.wait(timeout: .now() + Self.exitGrace) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + Self.exitGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        _ = stdoutClosed.wait(timeout: .now() + Self.drainGrace)
        _ = stderrClosed.wait(timeout: .now() + Self.drainGrace)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil

        if timedOut {
            throw UsageError.commandFailed("\(command.executable.lastPathComponent) timed out after \(Int(command.timeout))s")
        }
        return lock.withLock {
            CommandResult(status: process.terminationStatus, stdout: stdoutData, stderr: stderrData)
        }
    }

    /// Hands each chunk read from `pipe` to `append`; the semaphore signals at end of file.
    private func collect(_ pipe: Pipe, append: @escaping @Sendable (Data) -> Void) -> DispatchSemaphore {
        let closed = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                closed.signal()
            } else {
                append(chunk)
            }
        }
        return closed
    }
}
