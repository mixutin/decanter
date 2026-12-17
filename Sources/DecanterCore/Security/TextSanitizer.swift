import Foundation

/// Makes text that comes from inside a bottle (file names, link targets, program output) safe to
/// show in a terminal: C0 and C1 control characters (ESC, BEL, CSI, …) and DEL become visible
/// `\u{…}` escapes, so a program cannot send terminal escape sequences (rewrite the clipboard with
/// OSC 52, retitle the window, hide or forge lines) through Decanter's output.
public enum TextSanitizer {
    /// `text` with every control character other than newline and tab escaped. With
    /// `keepNewlines: false`, newlines and tabs are escaped too (for single table cells / lines).
    public static func visible(_ text: String, keepNewlines: Bool = false) -> String {
        var out = ""
        out.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isControl = value < 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F)
                || value == 0x2028 || value == 0x2029
            if isControl && !(keepNewlines && (scalar == "\n" || scalar == "\t")) {
                out += "\\u{" + String(value, radix: 16, uppercase: true) + "}"
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
