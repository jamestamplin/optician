import Foundation

/// A host or alias in the user's SSH configuration. Keep the host separate
/// from the fixed commands and leave user, port and identity to ssh_config.
public struct RemoteMac: Sendable {
    public let host: String
    let runner: any CommandRunner

    public init?(host: String?, runner: any CommandRunner = ProcessRunner()) {
        guard let host, host.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,252}/) != nil else { return nil }
        self.host = host
        self.runner = runner
    }

    func command(_ script: String, input: Data? = nil, isComplete: (@Sendable (Data) -> Bool)? = nil,
                 timeout: TimeInterval) -> Command {
        Command(URL(fileURLWithPath: "/usr/bin/ssh"), [
            input == nil ? "-nT" : "-T", "-oBatchMode=yes", "-oConnectTimeout=5", "-oStrictHostKeyChecking=yes",
            "-oUpdateHostKeys=no", "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oForwardX11=no",
            "-oPermitLocalCommand=no", "-oRemoteCommand=none", "--", host, script,
        ], input: input, isComplete: isComplete, timeout: timeout)
    }
}
