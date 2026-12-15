import Foundation

// MARK: - HTTP

public protocol HTTPTransport: Sendable {
    /// Sends the request and returns the body and HTTP status code.
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    /// Ephemeral: keeps no cookies or cache between polls.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        // Caps the whole request, not just silences, so a trickling response
        // can't hold a refresh open (the default is 7 days).
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UsageError.unexpectedResponse("not an HTTP response")
        }
        return (data, http.statusCode)
    }
}

extension URLRequest {
    static func usageRequest(_ url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("UsageBar/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }
}

// MARK: - Child processes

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
    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) async throws -> CommandResult
}

public struct ProcessRunner: CommandRunner {
    public init() {}

    public func run(_ executable: URL, arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        let job = ProcessJob(executable: executable, arguments: arguments, timeout: timeout)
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
    /// After the timeout, how long SIGTERM gets before SIGKILL.
    static let killGrace: TimeInterval = 2
    /// After the child exits, how long to wait for its pipes to close. A
    /// process it started in the background can hold them open indefinitely.
    static let drainGrace: TimeInterval = 1

    private let process = Process()
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    init(executable: URL, arguments: [String], timeout: TimeInterval) {
        process.executableURL = executable
        process.arguments = arguments
        // A scratch directory, so tools that look at their working directory find nothing of ours.
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        self.timeout = timeout
    }

    func runToCompletion() throws -> CommandResult {
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stdoutClosed = collect(stdout) { [self] chunk in lock.withLock { stdoutData.append(chunk) } }
        let stderrClosed = collect(stderr) { [self] chunk in lock.withLock { stderrData.append(chunk) } }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + Self.killGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        _ = stdoutClosed.wait(timeout: .now() + Self.drainGrace)
        _ = stderrClosed.wait(timeout: .now() + Self.drainGrace)
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil

        if timedOut {
            throw UsageError.commandFailed("\(process.executableURL?.lastPathComponent ?? "command") timed out after \(Int(timeout))s")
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
