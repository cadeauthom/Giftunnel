import Foundation
import GiftunnelAskpassKit

/// A fully resolved ssh invocation: executable, argument array (never a shell
/// string) and environment.
public struct SSHCommand: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    var environment: [String: String]
}

/// Builds the `ssh -D -N -F` command of ARCHITECTURE §5.
enum SSHCommandBuilder {
    /// Set in ssh's environment, so inherited by `giftunnel-askpass`. When the user
    /// cancels a dialog, askpass writes this line on stderr (ssh's stderr, read by the
    /// app) and sends SIGTERM to its process group: ssh and its ProxyCommand (§5.1).
    static let cancelLineVariable = AskpassEnvironment.cancelLineVariable

    /// The cancel line of one launch. The random token, new for each ssh, keeps a
    /// server from faking a cancel with a banner line (also written on ssh's stderr).
    static func cancelLine(token: String) -> String {
        "giftunnel-askpass: cancelled by the user (\(token))"
    }

    public static func build(
        profile: Config.Profile,
        candidate: Config.Candidate,
        defaults: Config.Defaults,
        configPath: String,
        askpassPath: String,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        askpassSocket: String? = nil,
        cancelToken: String = UUID().uuidString
    ) -> SSHCommand {
        let timeout = candidate.connectTimeoutSeconds ?? defaults.connectTimeoutSeconds
        // -D first: the port is the first thing seen in `ps` (user 2026-12-08). The
        // generic options are in the -F file (SSHConfigFile); the options of the profile
        // and candidate stay here.
        var arguments = [
            "-D", "127.0.0.1:\(profile.port)",
            "-N",
            "-F", configPath,
            "-o", "ConnectTimeout=\(timeout)",
        ]
        if !profile.interactive {
            arguments += ["-o", "BatchMode=yes"]
        }
        if profile.autoRestart {
            arguments += ["-o", "PreferredAuthentications=publickey"]
        }
        arguments += ["--", candidate.host]

        return SSHCommand(
            executable: ConfigValidation.expandTilde(defaults.sshPath, homeDirectory: homeDirectory),
            arguments: arguments,
            environment: environment(askpassPath: askpassPath, base: baseEnvironment, socket: askpassSocket,
                                     cancelToken: cancelToken)
        )
    }

    /// The app environment plus the askpass variables. `socket`: the app's control socket,
    /// where askpass asks whether a terminal waits for the prompt (§5.1); the token names
    /// the launch there.
    static func environment(askpassPath: String, base: [String: String], socket: String?,
                            cancelToken: String) -> [String: String] {
        var env = base
        env["SSH_ASKPASS"] = askpassPath
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env[SSHCommandBuilder.cancelLineVariable] = cancelLine(token: cancelToken)
        env[AskpassEnvironment.tokenVariable] = socket == nil ? nil : cancelToken
        env[AskpassEnvironment.socketVariable] = socket
        if env["DISPLAY"] == nil {
            env["DISPLAY"] = ":0"
        }
        return env
    }
}
