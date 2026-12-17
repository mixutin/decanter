import Foundation

/// Everything needed to start one child process.
public struct ProcessSpec: Hashable, Sendable {
    public var executable: URL
    public var arguments: [String]
    /// COMPLETE environment for the child. An empty dictionary means "inherit this process's
    /// environment" (see `ProcessRunner`).
    public var environment: [String: String]
    public var currentDirectory: URL?

    public init(executable: URL, arguments: [String] = [], environment: [String: String] = [:],
                currentDirectory: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
    }

    /// Shell-quoted single line (executable + arguments), for logs and for ShortcutBuilder.
    public var commandLine: String {
        ([executable.path] + arguments).map(ProcessSpec.shellQuote).joined(separator: " ")
    }

    /// Returns `s` unchanged when it only contains `[A-Za-z0-9_./=:,+-@%]`, otherwise wraps it in
    /// single quotes, writing embedded `'` as `'\''`. The empty string becomes `''`.
    public static func shellQuote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        if s.unicodeScalars.allSatisfy({ isShellSafe($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isShellSafe(_ c: Unicode.Scalar) -> Bool {
        switch c {
        case "A"..."Z", "a"..."z", "0"..."9":
            return true
        case "_", ".", "/", "=", ":", ",", "+", "-", "@", "%":
            return true
        default:
            return false
        }
    }
}

/// Outcome of a process run to completion.
public struct ProcessResult: Sendable {
    public var status: Int32
    /// stdout+stderr interleaved.
    public var output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}
