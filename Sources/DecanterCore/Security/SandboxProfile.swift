import Foundation

/// Generates the macOS sandbox (Seatbelt, SBPL) profile every Wine process of a `.sandboxed`
/// bottle runs under, via `/usr/bin/sandbox-exec -f <profile>`.
///
/// The profile starts from `(allow default)` so Wine keeps working (Mach services, IOKit for
/// graphics, …) and then takes away what matters for keeping the Mac clean (later rules win):
///
/// * writes: only the bottle's prefix, temporary folders and a few devices. NOT the bottle folder
///   itself (bottle.json lives there), not Decanter's own data, not your home folder, and not
///   Wine's per-user server folder in /tmp except this bottle's own server directory.
/// * hard links: none (a link to a home-folder file inside the prefix would expose it).
/// * reads of file contents and extended attributes: nothing in your home folder or on external
///   volumes, except the prefix, the Wine runtime, ~/Library/Fonts and the folders you shared
///   read-only. (Listing metadata — names, sizes — stays allowed; Wine needs stat/realpath.)
/// * starting programs: nothing from a writable place (prefix, temporary folders), your home
///   folder or external volumes, except the Wine runtime itself; never osascript, open,
///   launchctl, … No launchd jobs (`job-creation`), no LaunchServices opens (`lsopen`), no login
///   items, no Apple Events, no synthetic keyboard/mouse events (`hid-control`), no reading or
///   writing other apps' preferences, optionally no clipboard.
/// * Unix-domain sockets: only this bottle's own wineserver socket and the system log (plus the
///   DNS resolver when the network is on) — not ssh-agent, Docker, tmux, gpg-agent, other bottles.
/// * optionally no IP networking and no DNS.
public struct SandboxProfile: Sendable {
    public static let sandboxExecPath = "/usr/bin/sandbox-exec"

    /// True when this host can sandbox processes (macOS with /usr/bin/sandbox-exec).
    public static var isSupported: Bool {
        #if os(macOS)
        return FileManager.default.isExecutableFile(atPath: sandboxExecPath)
        #else
        return false
        #endif
    }

    /// Programs a sandboxed bottle may never start, wherever they are copied from is covered by
    /// the "no exec from writable places" rule: ways to persist (launch agents, cron, login items
    /// via AppleScript), to leave the sandbox through another app (open, osascript, automator,
    /// shortcuts) or to escalate / move data elsewhere.
    public static let blockedExecutables = [
        "/usr/bin/open",
        "/usr/bin/osascript",
        "/bin/launchctl",
        "/usr/bin/automator",
        "/usr/bin/shortcuts",
        "/usr/bin/defaults",
        "/usr/bin/crontab",
        "/usr/bin/at",
        "/usr/sbin/installer",
        "/usr/bin/security",
        "/usr/bin/sudo",
        "/usr/bin/login",
        "/usr/bin/ssh",
        "/usr/bin/sftp",
        "/usr/bin/scp",
    ]

    /// Folders under which writes are allowed for every bottle (temporary files; Metal shader
    /// caches live in /var/folders).
    static let alwaysWritable = ["/private/tmp", "/private/var/folders"]

    /// Device files every bottle may write (Wine opens these by name).
    static let writableDevices = ["/dev/null", "/dev/zero", "/dev/random", "/dev/urandom", "/dev/tty",
                                  "/dev/dtracehelper"]

    /// The Unix socket of the system DNS resolver; blocked with the network so a program cannot
    /// smuggle data out in DNS queries either.
    static let dnsResolverSocket = "/private/var/run/mDNSResponder"
    /// The system log socket (libc's syslog); harmless and used by system libraries.
    static let syslogSocket = "/private/var/run/syslog"

    /// Mach services a bottle may never look up: login items / background task registration
    /// (persistence), screen capture.
    static let blockedServiceRegexes = [
        #"^com\.apple\.coreservices\.sharedfilelistd"#,
        #"^com\.apple\.backgroundtaskmanagement"#,
    ]
    static let blockedServices = [
        "com.apple.screencapture.interactive",
        "com.apple.replayd",
    ]
    /// The clipboard (pasteboard) service, blocked when the bottle's clipboard access is off.
    static let pasteboardService = "com.apple.pasteboard.1"

    /// Preference domains a bottle may read (global settings AppKit and Wine's Mac driver need).
    /// Every other domain — other apps' settings, recent documents, account identifiers,
    /// licence keys — is unreadable.
    static let readablePreferenceDomains = [
        "kCFPreferencesAnyApplication",
        "com.apple.HIToolbox", "com.apple.AppKit", "com.apple.CoreGraphics", "com.apple.universalaccess",
        "com.apple.Accessibility", "com.apple.ATS", "com.apple.CoreText", "com.apple.Metal",
        "com.apple.opengl", "com.apple.coreaudio", "com.apple.audio.CoreAudio", "com.apple.security",
        "com.apple.security.revocation", "com.apple.CFNetwork", "com.apple.LaunchServices",
        "com.apple.driver.AppleHIDMouse", "com.apple.driver.AppleBluetoothMultitouch.trackpad",
        "com.apple.AppleMultitouchTrackpad", "com.apple.inputsources",
        "org.winehq.wine", "wine", "wine64", "wine-preloader", "wine64-preloader", "wineserver",
    ]

    /// `/private/tmp/.wine-<uid>`: where Wine keeps every prefix's server directory.
    public static func wineServerRoot(uid: UInt32) -> String {
        "/private/tmp/.wine-\(uid)"
    }

    /// The server directory Wine uses for `prefix`: `/private/tmp/.wine-<uid>/server-<dev>-<ino>`
    /// with the prefix's device and inode numbers in lowercase hex (as Wine formats them, with
    /// `%llx` of the values widened to 64 bits). nil when the prefix cannot be examined.
    public static func wineServerDirectory(prefix: URL, uid: UInt32) -> String? {
        var info = stat()
        guard stat(SafePath.resolved(prefix).path, &info) == 0 else { return nil }
        let device = UInt64(bitPattern: Int64(info.st_dev))
        let inode = UInt64(info.st_ino)
        return wineServerRoot(uid: uid) + "/server-" + String(device, radix: 16) + "-" + String(inode, radix: 16)
    }

    /// The current user's id.
    static var currentUID: UInt32 { UInt32(getuid()) }

    /// SBPL profile text for `bottle`. Deterministic for the same inputs and file system state
    /// (paths are canonicalised with `SafePath.resolved`, which looks at symbolic links, and the
    /// prefix's device/inode numbers name its wineserver directory). `home` is the user's home
    /// folder (a test passes a stand-in). `extraExecutable` are files that may be started even
    /// though they live in a writable place (the staged winetricks script).
    public static func make(bottle: Bottle, runtime: WineRuntime, home: URL,
                            extraReadable: [URL] = [], extraWritable: [URL] = [],
                            extraExecutable: [URL] = [], uid: UInt32? = nil) -> String {
        let prefix = SafePath.resolved(bottle.prefixURL).path
        let homePath = SafePath.resolved(home).path
        let runtimeRoot = SafePath.resolved(runtime.root).path
        let settings = bottle.settings
        let uid = uid ?? currentUID
        let serverRoot = wineServerRoot(uid: uid)
        let serverDirectory = wineServerDirectory(prefix: bottle.prefixURL, uid: uid)

        var writable = [prefix] + alwaysWritable
        writable += extraWritable.map { SafePath.resolved($0).path }

        var readable = [
            runtimeRoot,
            prefix,
            SafePath.resolved(home.appendingPathComponent("Library/Fonts", isDirectory: true)).path,
        ]
        readable += settings.sharedFolders
            .filter { $0.hasPrefix("/") && SharedFolderPolicy.isUsable($0, home: home) }
            .map { SafePath.resolved(URL(fileURLWithPath: $0, isDirectory: true)).path }
        readable += extraReadable.map { SafePath.resolved($0).path }

        var lines: [String] = [
            "(version 1)",
            ";; Generated by Decanter for bottle \(bottle.id.uuidString.lowercased()).",
            ";; Rewritten before every launch; edits are lost.",
            "(allow default)",
            "",
            ";; Writes: only the prefix (not the bottle folder: bottle.json must not change), temp, a few devices.",
            "(deny file-write*)",
            "(allow file-write*",
        ]
        lines += unique(writable).map { "    (subpath \(quote($0)))" }
        lines += writableDevices.map { "    (literal \(quote($0)))" }
        lines += ["    (subpath \"/dev/fd\"))"]
        lines += [
            ";; Wine's server folder is shared by all bottles: only this bottle's own server directory.",
            "(deny file-write* (subpath \(quote(serverRoot))))",
        ]
        if let serverDirectory = serverDirectory {
            lines.append("(allow file-write* (subpath \(quote(serverDirectory))))")
        }
        lines += [
            ";; No hard links (a link to a home-folder file inside the prefix would expose it).",
            "(deny file-link)",
        ]

        lines += [
            "",
            ";; Reads: nothing in the home folder or on external volumes except what Wine needs.",
            "(deny file-read-data",
        ]
        lines += homeAliases(homePath).map { "    \($0)" }
        lines += ["    (subpath \"/Volumes\"))"]
        lines += ["(deny file-read-xattr"]
        lines += homeAliases(homePath).map { "    \($0)" }
        lines += ["    (subpath \"/Volumes\"))"]
        let readableRules = ["    (literal \(quote(homePath)))"] + unique(readable).map { "    (subpath \(quote($0)))" }
        lines += ["(allow file-read-data"] + readableRules
        lines[lines.count - 1] += ")"
        lines += ["(allow file-read-xattr"] + readableRules
        lines[lines.count - 1] += ")"

        lines += [
            "",
            ";; Starting programs: nothing from writable places, the home folder or external volumes,",
            ";; except the Wine runtime; never the persistence and escape helpers.",
            "(deny process-exec",
        ]
        let execDenied = [prefix] + alwaysWritable + extraWritable.map { SafePath.resolved($0).path }
            + [homePath, "/Volumes"]
        lines += unique(execDenied).map { "    (subpath \(quote($0)))" }
        lines[lines.count - 1] += ")"
        lines += ["(allow process-exec", "    (subpath \(quote(runtimeRoot)))"]
        lines += unique(extraExecutable.map { SafePath.resolved($0).path }).map { "    (literal \(quote($0)))" }
        lines[lines.count - 1] += ")"
        lines += ["(deny process-exec"]
        lines += blockedExecutables.map { "    (literal \(quote($0)))" }
        lines[lines.count - 1] += ")"
        lines += [
            ";; No launchd jobs, no LaunchServices opens, no Apple Events, no synthetic input events.",
            "(deny job-creation)",
            "(deny lsopen)",
            "(deny appleevent-send)",
            "(deny hid-control)",
            "(deny mach-lookup",
        ]
        lines += blockedServices.map { "    (global-name \(quote($0)))" }
        lines += blockedServiceRegexes.map { "    (global-name-regex #\"\($0)\")" }
        lines[lines.count - 1] += ")"
        if !settings.clipboardAccess {
            lines += [";; Clipboard off.", "(deny mach-lookup (global-name \(quote(pasteboardService))))"]
        }
        lines += [
            ";; Preferences: no writes; reads only of global settings.",
            "(deny user-preference-write)",
            "(deny user-preference-read)",
            "(allow user-preference-read",
        ]
        lines += readablePreferenceDomains.map { "    (preference-domain \(quote($0)))" }
        lines[lines.count - 1] += ")"

        lines += [
            "",
            ";; Unix sockets: only this bottle's wineserver and the system log (ssh-agent, Docker, tmux,",
            ";; gpg-agent and other bottles' wineservers are unreachable).",
            "(deny network-outbound (remote unix-socket (path-regex #\"^/\")))",
            "(allow network-outbound (remote unix-socket (path-literal \(quote(syslogSocket)))))",
        ]
        if let serverDirectory = serverDirectory {
            lines.append("(allow network-outbound (remote unix-socket (path-literal \(quote(serverDirectory + "/socket")))))")
        }
        if settings.networkAccess {
            lines.append("(allow network-outbound (remote unix-socket (path-literal \(quote(dnsResolverSocket)))))")
        } else {
            lines += [
                "",
                ";; Network off: no IP, no DNS, no network lookups through the automounter.",
                "(deny network-outbound (remote ip \"*:*\"))",
                "(deny network-inbound (local ip \"*:*\"))",
                "(deny network-bind (local ip \"*:*\"))",
                "(deny file-read-metadata (subpath \"/net\") (subpath \"/System/Volumes/Data/net\") (subpath \"/Network\"))",
                "(deny mach-lookup (global-name-regex #\"^com\\.apple\\.nsurlsessiond\"))",
            ]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Filters naming the home folder: its canonical path, the same path through the
    /// /System/Volumes/Data firmlink, and (for plain ASCII paths) a case-insensitive regex, because
    /// the default APFS volume is case-insensitive.
    static func homeAliases(_ homePath: String) -> [String] {
        var filters = ["(subpath \(quote(homePath)))"]
        if !homePath.hasPrefix("/System/Volumes/Data/") {
            filters.append("(subpath \(quote("/System/Volumes/Data" + homePath)))")
        }
        if let regex = caseInsensitiveRegex(homePath) {
            filters.append("(regex #\"^\(regex)$\")")
            filters.append("(regex #\"^\(regex)/\")")
        }
        return filters
    }

    /// `path` as a regex body matching any letter case, or nil when it has characters other than
    /// printable ASCII (no quote or backslash), for which no regex is generated.
    static func caseInsensitiveRegex(_ path: String) -> String? {
        var out = ""
        for scalar in path.unicodeScalars {
            guard scalar.value >= 0x20, scalar.value < 0x7F, scalar != "\"", scalar != "\\" else { return nil }
            let c = Character(scalar)
            if c.isLetter {
                out += "[\(c.uppercased())\(c.lowercased())]"
            } else if ".+*?()[]{}|^$".contains(c) {
                out += "\\" + String(c)
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// SBPL string literal: wrapped in double quotes, with backslash and double quote escaped.
    /// NUL, newlines and every other control character are dropped (they have no business in a
    /// path, and a newline must never be able to end the literal and start a new rule).
    public static func quote(_ path: String) -> String {
        var out = "\""
        for scalar in path.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    private static func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
