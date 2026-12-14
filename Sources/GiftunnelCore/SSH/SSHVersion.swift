import Foundation

/// `ssh -V` prints its version on stderr, e.g. `OpenSSH_9.9p2, LibreSSL 3.3.6`.
public enum SSHVersion {
    /// First non-empty line of the output, trimmed.
    public static func parse(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// Runs `<sshPath> -V`. `nil` if ssh cannot be run or prints nothing.
    public static func query(sshPath: String, runner: CommandRunner = SystemCommandRunner()) -> String? {
        guard let result = try? runner.run(sshPath, ["-V"]) else { return nil }
        return parse(result.stderr) ?? parse(result.stdout)
    }
}
