import Foundation

/// A command-line usage mistake. Printed with the usage text; exit status 64.
struct UsageError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A plain error with a message, printed as `error: <message>`; exit status 1.
struct CLIError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Requests a specific exit status without printing anything more.
struct ExitCode: Error {
    let code: Int32
    init(_ code: Int32) { self.code = code }
}

/// Small hand-rolled argument parser.
///
/// Supports positionals, `--flag`, `--key value`, `--key=value` and a `--` separator after
/// which everything is passed through untouched. Which `--key` options take a value is given
/// by `valueOptions`; any other `--name` is a boolean flag. `-h` is treated as `--help`.
struct Arguments {
    /// Options that always take a value (`--name N` / `--name=N`).
    static let defaultValueOptions: Set<String> = [
        "name", "runtime", "windows", "arch", "graphics", "pin", "bottle", "dir", "isolation",
    ]

    var positionals: [String] = []
    var flags: Set<String> = []
    var options: [String: String] = [:]
    var passthrough: [String] = []

    init(_ argv: [String], valueOptions: Set<String> = Arguments.defaultValueOptions) throws {
        var index = 0
        while index < argv.count {
            let arg = argv[index]
            if arg == "--" {
                passthrough = Array(argv[(index + 1)...])
                break
            }
            if arg.hasPrefix("--") && arg.count > 2 {
                let body = String(arg.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    let key = String(body[..<eq])
                    let value = String(body[body.index(after: eq)...])
                    if key.isEmpty {
                        throw UsageError("invalid option '\(arg)'")
                    }
                    options[key] = value
                } else if valueOptions.contains(body) {
                    let next = index + 1
                    if next >= argv.count || argv[next] == "--" {
                        throw UsageError("option --\(body) requires a value")
                    }
                    options[body] = argv[next]
                    index += 1
                } else {
                    flags.insert(body)
                }
            } else if arg == "-h" {
                flags.insert("help")
            } else {
                positionals.append(arg)
            }
            index += 1
        }
    }

    func flag(_ name: String) -> Bool {
        flags.contains(name)
    }

    func option(_ name: String) -> String? {
        options[name]
    }

    func positional(_ index: Int) -> String? {
        index < positionals.count ? positionals[index] : nil
    }

    /// The positional at `index`, or a usage error naming what is missing.
    func require(_ index: Int, _ what: String) throws -> String {
        guard let value = positional(index) else {
            throw UsageError("missing \(what)")
        }
        return value
    }

    /// Positionals from `index` on (empty when there are fewer).
    func rest(from index: Int) -> [String] {
        index < positionals.count ? Array(positionals[index...]) : []
    }

    /// Rejects flags and options the command does not understand, and extra positionals.
    func validate(flags allowedFlags: Set<String> = [], options allowedOptions: Set<String> = [],
                  maxPositionals: Int? = nil) throws {
        for f in flags.sorted() where !allowedFlags.contains(f) {
            if allowedOptions.contains(f) {
                throw UsageError("option --\(f) requires a value")
            }
            throw UsageError("unknown option --\(f)")
        }
        for key in options.keys.sorted() where !allowedOptions.contains(key) {
            throw UsageError("unknown option --\(key)")
        }
        if let max = maxPositionals, positionals.count > max {
            throw UsageError("unexpected argument '\(positionals[max])'")
        }
    }
}
