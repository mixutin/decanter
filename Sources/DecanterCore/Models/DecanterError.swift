import Foundation

public enum DecanterError: Error, LocalizedError, Equatable {
    case bottleNotFound(String)
    case bottleAlreadyExists(String)
    case invalidBottleName(String)
    case runtimeNotFound(String)
    case noRuntimeInstalled
    case programNotFound(String)
    case processFailed(command: String, status: Int32, output: String)
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case invalidFile(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .bottleNotFound(let n): return "No bottle named “\(n)”."
        case .bottleAlreadyExists(let n): return "A bottle named “\(n)” already exists."
        case .invalidBottleName(let n): return "“\(n)” is not a valid bottle name."
        case .runtimeNotFound(let id): return "Wine runtime “\(id)” is not installed."
        case .noRuntimeInstalled:
            return "No Wine runtime found. Install one with `decanter runtimes install` or Homebrew."
        case .programNotFound(let p): return "Program not found: \(p)"
        case .processFailed(let cmd, let status, let output):
            return "\(cmd) exited with status \(status).\n\(output)"
        case .downloadFailed(let why): return "Download failed: \(why)"
        case .checksumMismatch(let e, let a): return "Checksum mismatch (expected \(e), got \(a))."
        case .invalidFile(let why): return "Invalid file: \(why)"
        case .unsupported(let why): return "Unsupported: \(why)"
        }
    }
}
