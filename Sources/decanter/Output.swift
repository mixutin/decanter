import Foundation
import DecanterCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum Terminal {
    static var stdinIsTTY: Bool { isatty(STDIN_FILENO) != 0 }
    static var stderrIsTTY: Bool { isatty(STDERR_FILENO) != 0 }
}

/// Writes to standard error (no newline added).
func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
}

/// Prints a line to standard error.
func printErr(_ text: String) {
    writeStderr(text + "\n")
}

/// Prints rows as left-aligned columns separated by two spaces, with an upper-case header.
/// Cells are passed through `TextSanitizer.visible` (names and paths come from inside bottles and
/// must not carry terminal escape sequences).
func printTable(headers: [String], rows rawRows: [[String]]) {
    let rows = rawRows.map { row in row.map { TextSanitizer.visible($0) } }
    let columnCount = headers.count
    var widths = headers.map { $0.count }
    for row in rows {
        for (i, cell) in row.enumerated() where i < columnCount {
            widths[i] = max(widths[i], cell.count)
        }
    }
    func line(_ cells: [String]) -> String {
        var parts: [String] = []
        for i in 0..<columnCount {
            let cell = i < cells.count ? cells[i] : ""
            if i == columnCount - 1 {
                parts.append(cell)
            } else {
                parts.append(cell + String(repeating: " ", count: max(0, widths[i] - cell.count)))
            }
        }
        var text = parts.joined(separator: "  ")
        while text.hasSuffix(" ") { text.removeLast() }
        return text
    }
    print(line(headers.map { $0.uppercased() }))
    for row in rows {
        print(line(row))
    }
}

/// Prints text that came from a bottle (program output, file names): control characters other
/// than newline and tab are shown as `\u{…}` escapes.
func printUntrusted(_ text: String) {
    let safe = TextSanitizer.visible(text, keepNewlines: true)
    print(safe, terminator: safe.hasSuffix("\n") ? "" : "\n")
}

/// "12.3 MB" style sizes (decimal units).
func formatBytes(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1000 && unit < units.count - 1 {
        value /= 1000
        unit += 1
    }
    if unit == 0 { return "\(bytes) B" }
    return String(format: "%.1f", value) + " " + units[unit]
}

/// Asks a yes/no question on the terminal; default is No.
func confirm(_ question: String) -> Bool {
    writeStderr("\(question) [y/N] ")
    guard let answer = readLine() else { return false }
    let a = answer.trimmingCharacters(in: .whitespaces).lowercased()
    return a == "y" || a == "yes"
}

/// A textual progress bar on standard error. Safe to update from any thread.
final class ProgressBar: @unchecked Sendable {
    private let lock = NSLock()
    private let label: String
    private let isTTY: Bool
    private let width = 30
    private var lastPercent = -1
    private var lastDecile = -1
    private var finished = false

    init(label: String) {
        self.label = label
        self.isTTY = Terminal.stderrIsTTY
    }

    func update(_ fraction: Double) {
        guard fraction.isFinite else { return }
        let f = min(max(fraction, 0), 1)
        let percent = Int(f * 100)
        lock.lock()
        defer { lock.unlock() }
        if finished || percent == lastPercent { return }
        lastPercent = percent
        if isTTY {
            let filled = min(width, Int(f * Double(width)))
            let bar = String(repeating: "#", count: filled) + String(repeating: "-", count: width - filled)
            writeStderr("\r\(label) [\(bar)] \(percent)%")
        } else {
            let decile = percent / 10
            if decile != lastDecile {
                lastDecile = decile
                writeStderr("\(label): \(percent)%\n")
            }
        }
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        if finished { return }
        finished = true
        if isTTY && lastPercent >= 0 {
            writeStderr("\n")
        }
    }
}
