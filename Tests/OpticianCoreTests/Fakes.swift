import Foundation
@testable import OpticianCore

/// Answers every request with one canned response and remembers what it was asked.
actor FakeHTTP: HTTPTransport {
    private let status: Int
    private let body: Data
    private(set) var requests: [URLRequest] = []

    init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        return (body, status)
    }
}

/// Runs no real processes: hands each command to a closure.
struct FakeRunner: CommandRunner {
    let handler: @Sendable (URL, [String]) throws -> CommandResult

    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        try handler(executable, arguments)
    }

    static func exiting(_ status: Int32, stdout: Data = Data(), stderr: String = "") -> FakeRunner {
        FakeRunner { _, _ in CommandResult(status: status, stdout: stdout, stderr: Data(stderr.utf8)) }
    }
}

/// A file path that does not exist.
let missingFile = URL(fileURLWithPath: "/nonexistent/optician-test/\(UUID().uuidString)")

/// Writes `data` to a fresh temporary file and returns its URL.
func temporaryFile(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("optician-test-\(UUID().uuidString).json")
    try data.write(to: url)
    return url
}
