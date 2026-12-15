import Foundation

// MARK: - HTTP

public protocol HTTPTransport: Sendable {
    /// Sends the request and returns the body and HTTP status code.
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionTransport: HTTPTransport {
    /// Ephemeral: keeps no cookies or cache between polls.
    private static let session = URLSession(configuration: .ephemeral)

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
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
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

/// One child process, run to completion on a background thread. A class so the
/// timeout and stderr reader can reach it from their own threads.
private final class ProcessJob: @unchecked Sendable {
    private let process = Process()
    private let timeout: TimeInterval
    private var stderrData = Data()
    private var timedOut = false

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
        try process.run()

        let killer = DispatchWorkItem { [self] in
            guard process.isRunning else { return }
            timedOut = true
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Drain stderr on its own thread: a child that fills one pipe while we
        // wait on the other would never exit.
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { [self] in
            stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
            stderrDone.signal()
        }
        let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
        stderrDone.wait()
        process.waitUntilExit()
        killer.cancel()

        if timedOut {
            throw UsageError.commandFailed("\(process.executableURL?.lastPathComponent ?? "command") timed out after \(Int(timeout))s")
        }
        return CommandResult(status: process.terminationStatus, stdout: stdoutData, stderr: stderrData)
    }
}
