import Foundation

/// Finds a tool's CLI and the environment to run it in.
public protocol ToolLocator: Sendable {
    func locate(_ name: String) async -> URL?
    func environment() async -> [String: String]
}

/// Finds tools the way the user's terminal would. An app started by launchd
/// gets a bare environment, with no Homebrew or nvm on its PATH, so this asks
/// the user's shell once for its PATH and the tools' config variables.
/// `defaults write local.optician <tool>Path /path/to/<tool>` overrides the search.
public actor ShellToolLocator: ToolLocator {
    /// Taken from the shell: where to look, and where the tools keep their config.
    static let sharedVariables: Set = ["PATH", "CODEX_HOME", "CLAUDE_CONFIG_DIR"]
    static let marker = "__OPTICIAN_ENV__"
    /// Searched when the shell can't be asked.
    static let fallbackPath = ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    /// A tool that isn't found asks the shell again after this long, in case it was installed since.
    static let reaskAfter: TimeInterval = 5 * 60

    private let runner: CommandRunner
    private let shell: URL
    private let base: [String: String]
    private let override: @Sendable (String) -> String?
    private var shared: [String: String]?
    private var asking: Task<[String: String], Never>?
    private var askedAt: Date?

    public init(
        runner: CommandRunner = ProcessRunner(),
        shell: URL = ShellToolLocator.loginShell,
        base: [String: String] = ProcessInfo.processInfo.environment,
        override: @escaping @Sendable (String) -> String? = { UserDefaults.standard.string(forKey: "\($0)Path") }
    ) {
        self.runner = runner
        self.shell = shell
        self.base = base
        self.override = override
    }

    /// The account's login shell; launchd doesn't always set SHELL.
    public static var loginShell: URL {
        if let entry = getpwuid(getuid()), let path = entry.pointee.pw_shell {
            return URL(fileURLWithPath: String(cString: path))
        }
        return URL(fileURLWithPath: "/bin/zsh")
    }

    public func locate(_ name: String) async -> URL? {
        if let path = override(name) {
            return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        if let found = Self.search(name, in: await sharedEnvironment()) { return found }
        guard let askedAt, Date().timeIntervalSince(askedAt) > Self.reaskAfter else { return nil }
        shared = nil
        return Self.search(name, in: await sharedEnvironment())
    }

    public func environment() async -> [String: String] {
        base.merging(await sharedEnvironment()) { _, fromShell in fromShell }
    }

    /// Asks the shell once; callers arriving while it answers share the one request.
    private func sharedEnvironment() async -> [String: String] {
        if let shared { return shared }
        if let asking { return await asking.value }
        let task = Task { await askShell() }
        asking = task
        let variables = await task.value
        shared = variables
        asking = nil
        askedAt = Date()
        return variables
    }

    private func askShell() async -> [String: String] {
        // Interactive as well as login: nvm and most PATH additions live in
        // .zshrc or .bashrc, which only interactive shells read.
        let command = Command(shell, ["-i", "-l", "-c", "echo \(Self.marker); /usr/bin/env"],
                              environment: base.merging(["TERM": "dumb"]) { $1 }, timeout: 15)
        var variables = (try? await runner.run(command)).map { Self.parse(String(decoding: $0.stdout, as: UTF8.self)) } ?? [:]
        if variables["PATH"] == nil {
            variables["PATH"] = Self.fallbackPath.map { NSString(string: $0).expandingTildeInPath }.joined(separator: ":")
        }
        return variables
    }

    /// The shared variables from `env` output after the last marker line;
    /// anything the shell's startup files print before it is ignored.
    static func parse(_ output: String) -> [String: String] {
        guard let marker = output.range(of: marker + "\n", options: .backwards) else { return [:] }
        var variables: [String: String] = [:]
        for line in output[marker.upperBound...].split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<equals])
            if sharedVariables.contains(name) { variables[name] = String(line[line.index(after: equals)...]) }
        }
        return variables
    }

    private static func search(_ name: String, in variables: [String: String]) -> URL? {
        (variables["PATH"] ?? "").split(separator: ":")
            .lazy
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
