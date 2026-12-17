# Decanter architecture and API contract

Decanter is an open-source (MIT) macOS app for running Windows programs through Wine. It is
organised around **bottles**: isolated Wine prefixes, each with its own settings. It is not
affiliated with CodeWeavers or CrossOver and contains no code from them.

This file is the **binding contract** between modules. Public signatures listed here must
exist exactly as written (extra helpers are fine). Swift 5.9, macOS 13+. `DecanterCore` and
the `decanter` CLI must also compile on Linux with swift-corelibs-foundation / swift-foundation:

* No AppKit, SwiftUI, Combine, os.log, CryptoKit, or `NSWorkspace` in `DecanterCore` or `decanter`.
  If something is macOS-only, wrap it in `#if os(macOS)` and give a Linux fallback.
* For networking, add `#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif`.
* No third-party dependencies anywhere (SwiftPM cannot fetch them in all build environments).
  Write a SHA-256 by hand (`SHA256.swift`) rather than using CryptoKit.
* Use `Process` (not `posix_spawn`). Set `executableURL`, never the deprecated `launchPath`.
* Types crossing concurrency domains are `Sendable`. Prefer `final class ... : @unchecked Sendable`
  with an internal `NSLock` over actors when the type is used synchronously by the CLI.

## Layout

```
Package.swift
Sources/DecanterCore/
  Models/            Bottle, PinnedProgram, BottleSettings, WineRuntime, DecanterError,
                     DecanterPaths, DecanterPreferences           (ALREADY WRITTEN — do not change)
  Runtime/           RuntimeDiscovery, RuntimeCatalog, RuntimeInstaller, Downloader, SHA256
  Bottles/           BottleStore, PathMapper, RegistryCommand
  Launch/            WineEnvironment, ProcessSpec, ProcessRunner, WineLauncher
  Programs/          PEFile, ShellLink, ProgramScanner
  Integration/       Winetricks, ShortcutBuilder, Recipe, RecipeRunner, BundledRecipes
                     (built-in recipes embedded as JSON string literals; no resource bundle,
                     no `Bundle.module`, which traps when its bundle is not beside the executable)
Sources/decanter/    CLI (main.swift + Commands/*.swift), hand-rolled argument parsing
Sources/DecanterApp/ SwiftUI app (macOS only)
Tests/DecanterCoreTests/
scripts/build-app.sh  builds Decanter.app from the SwiftPM product
```

## Runtime/

```swift
public struct RuntimeDiscovery: Sendable {
    public init(paths: DecanterPaths = .default,
                searchRoots: [URL]? = nil)   // nil = platform defaults below
    /// All runtimes found, de-duplicated by resolved `root` path, sorted managed → gptk →
    /// appBundle → homebrew → custom, then by version descending.
    public func discover() -> [WineRuntime]
    /// The runtime with this id, or nil.
    public func runtime(id: String) -> WineRuntime?
    /// preferences.defaultRuntimeID if it resolves, else the first of discover(), else nil.
    public func defaultRuntime() -> WineRuntime?
    /// Validates `root` (must contain an executable bin/wine or bin/wine64), returns a .custom runtime.
    public static func inspect(root: URL, kind: RuntimeKind, name: String? = nil) -> WineRuntime?
}
```
Default search on macOS:
* managed: each subdirectory of `paths.runtimesRoot` that contains a `runtime.json`
  (a `WineRuntime` encoded as JSON, `root` stored relative-or-absolute) — written by RuntimeInstaller.
* appBundle: `/Applications/*.app/Contents/Resources/wine` and `~/Applications/...` — matches
  "Wine Stable.app", "Wine Devel.app", "Wine Staging.app", "Wine Crossover.app" etc.
  Version from the app's Info.plist `CFBundleShortVersionString` when readable.
* homebrew: `/opt/homebrew` and `/usr/local` when `bin/wine` or `bin/wine64` is there.
* gptk: `/usr/local/opt/game-porting-toolkit` and any runtime whose root contains
  `lib/external/D3DMetal.framework` → `supportsD3DMetal = true` (any kind may set it).
* custom: `DecanterPreferences.customRuntimes`.
On Linux: only managed + custom + `/usr` and `/usr/local` (kind .custom, name "System Wine").
Version detection for non-app runtimes: parse `wine --version` output (`wine-10.0 (Staging)` →
`10.0`) ONLY via a helper `static func parseVersion(_ output: String) -> String?`; discovery itself
must not spawn processes (it must be fast and side-effect free); use runtime.json / Info.plist / nil.

```swift
public struct RuntimeRelease: Codable, Hashable, Identifiable, Sendable {
    public var id: String          // e.g. "wine-stable-10.0"
    public var name: String        // "Wine Stable 10.0"
    public var version: String
    public var channel: String     // "stable" | "devel" | "staging" | "crossover"
    public var downloadURL: URL
    public var sizeBytes: Int64?
    public var sha256: String?
}

public struct RuntimeCatalog: Sendable {
    public init(session: URLSession = .shared)
    /// Lists installable builds from the open-source macOS Wine builds published at
    /// https://github.com/Gcenx/macOS_Wine_builds (releases API:
    /// https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases). Uses assets named like
    /// `wine-stable-10.0-osx64.tar.xz`, `wine-devel-…`, `wine-staging-…`. Newest first.
    public func fetchReleases() async throws -> [RuntimeRelease]
    /// Pure parser used by fetchReleases (tested offline with fixture JSON).
    public static func parseGitHubReleases(_ data: Data) throws -> [RuntimeRelease]
}

public final class Downloader: @unchecked Sendable {
    public init(session: URLSession = .shared)
    /// Downloads to `destination` (overwrites). Calls progress(0...1) when total size is known.
    /// If expectedSHA256 is non-nil, verifies and throws DecanterError.checksumMismatch.
    public func download(from url: URL, to destination: URL, expectedSHA256: String? = nil,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws
}

public enum SHA256 {
    public static func hex(of data: Data) -> String           // lowercase hex
    public static func hex(ofFileAt url: URL) throws -> String // streams in 1 MiB chunks
}

public struct RuntimeInstaller: Sendable {
    public init(paths: DecanterPaths = .default, downloader: Downloader = Downloader())
    /// Downloads the tarball, extracts with `/usr/bin/tar -xf` (Linux: `tar` on PATH) into
    /// `runtimesRoot/<release.id>/`, finds the directory containing bin/wine(64) anywhere inside
    /// (e.g. "Wine Stable.app/Contents/Resources/wine"), writes `runtime.json`, removes quarantine
    /// (`/usr/bin/xattr -dr com.apple.quarantine` on macOS, ignore failure), returns the runtime.
    /// Refuses (.unsupported) a release without a SHA-256 unless allowUnverified (CLI:
    /// `--allow-unverified`; the app never installs unverified builds).
    public func install(_ release: RuntimeRelease, allowUnverified: Bool = false,
                        progress: (@Sendable (Double) -> Void)? = nil) async throws -> WineRuntime
    public static func isVerifiable(_ release: RuntimeRelease) -> Bool
    /// Deletes a managed runtime's directory. Throws .unsupported for non-managed runtimes.
    public func uninstall(_ runtime: WineRuntime) throws
    /// Helper used by install and tests: first directory under `dir` (breadth-first, max depth 6)
    /// that contains bin/wine or bin/wine64 as a regular/executable file.
    public static func findWineRoot(in dir: URL) -> URL?
}
```

## Bottles/

```swift
public final class BottleStore: @unchecked Sendable {
    public init(paths: DecanterPaths = .default)
    public let paths: DecanterPaths
    /// Every bottle under bottlesRoot with a readable bottle.json, sorted by name (case-insensitive).
    public func list() throws -> [Bottle]
    /// Lookup by exact UUID string, else case-insensitive name. Throws .bottleNotFound.
    public func bottle(named nameOrID: String) throws -> Bottle
    /// Creates directory + bottle.json (does NOT run wineboot; WineLauncher.initializePrefix does).
    /// Name rules: 1–64 chars, no "/" or ":" , not "." or "..", unique case-insensitively.
    /// Directory name = name with unsafe chars replaced by "-"; uniquified with " 2", " 3" …
    /// Throws .unsupported for settings.arch == .win32 on macOS (Wine there is 64-bit/WoW64 only).
    public func create(name: String, runtimeID: String? = nil,
                       settings: BottleSettings = BottleSettings()) throws -> Bottle
    /// Writes bottle.json atomically (pretty-printed, sorted keys, ISO-8601 dates).
    public func save(_ bottle: Bottle) throws
    /// Renames (validates name) and saves. Directory is not moved.
    public func rename(_ bottle: Bottle, to newName: String) throws -> Bottle
    /// Removes the bottle directory entirely.
    public func delete(_ bottle: Bottle) throws
    /// Copies the whole bottle directory to a new one with a new id and name.
    public func duplicate(_ bottle: Bottle, as newName: String) throws -> Bottle
    public static func isValidName(_ name: String) -> Bool
}

/// Converts between Windows paths inside a bottle and host paths. Pure (no Wine needed).
public struct PathMapper: Sendable {
    public init(prefix: URL)
    /// "C:\\Program Files\\x.exe" → <prefix>/drive_c/Program Files/x.exe. Drive letters map via
    /// <prefix>/dosdevices/<letter>: symlink if present; "C:" falls back to drive_c; "Z:" falls
    /// back to "/" only while <prefix>/dosdevices does not exist (once it exists, a missing z:
    /// means the drive was removed — an isolated bottle — and Z: paths map to nil).
    /// Case-insensitive drive letter, accepts "/" or "\\" separators. nil for non-absolute input.
    public func hostURL(forWindowsPath path: String) -> URL?
    /// Host path inside drive_c → "C:\\...". Anything else → "Z:\\" + path with "\\" separators
    /// (only reachable while the bottle has drive Z:).
    public func windowsPath(forHostURL url: URL) -> String
    public func isInsideDriveC(_ url: URL) -> Bool
}

/// Builds `wine reg` argument lists. Pure.
public enum RegistryCommand {
    /// ["reg", "add", key, "/v", value, "/t", type, "/d", data, "/f"]
    public static func add(key: String, value: String, type: String = "REG_SZ", data: String) -> [String]
    /// ["reg", "delete", key, "/v", value, "/f"]
    public static func delete(key: String, value: String) -> [String]
    /// All `reg` invocations needed to apply settings (Windows version via
    /// HKCU\Software\Wine "Version"; RetinaMode y/n under HKCU\Software\Wine\Mac Driver).
    public static func commands(for settings: BottleSettings) -> [[String]]
}
```

## Launch/

```swift
public struct ProcessSpec: Hashable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]   // COMPLETE environment for the child
    public var currentDirectory: URL?
    public init(executable: URL, arguments: [String] = [], environment: [String: String] = [:],
                currentDirectory: URL? = nil)
    /// Shell-quoted single line, for logs and for ShortcutBuilder.
    public var commandLine: String { get }
}

public struct ProcessResult: Sendable {
    public var status: Int32
    public var output: String    // stdout+stderr interleaved
}

public final class ProcessRunner: @unchecked Sendable {
    public init()
    /// Runs to completion; captures output; optionally tees each output line to `log`
    /// (appending to a file, creating it if needed). Does not throw on non-zero status.
    public func run(_ spec: ProcessSpec, log: URL? = nil) async throws -> ProcessResult
    /// Starts without waiting; stdout/stderr go to `log` (or /dev/null). Returns the Process.
    @discardableResult
    public func spawn(_ spec: ProcessSpec, log: URL? = nil) throws -> Process
}

/// Composes the environment for a bottle. Pure.
public enum WineEnvironment {
    /// base (normally ProcessInfo.processInfo.environment) + Wine variables:
    /// WINEPREFIX, WINEDEBUG, WINEARCH (only for .win32), WINEMSYNC=1 / WINEESYNC=1 when enabled,
    /// MTL_HUD_ENABLED=1 when metalHUD, DXVK_ASYNC=1 when graphics == .dxvk && dxvkAsync,
    /// WINEDLLOVERRIDES built from: dxvk → "d3d9,d3d10core,d3d11,dxgi=n,b"; d3dmetal →
    /// "dxgi,d3d11,d3d12=n,b" (WINED3DMETAL=1 too); plus settings.dllOverrides; entries joined by ";",
    /// sorted by key for determinism; when graphics == .wined3d and no overrides the variable is absent.
    /// DYLD_FALLBACK_LIBRARY_PATH = runtime.libraryDirectories + existing value (":" joined), when
    /// non-empty; with no existing value, dyld's defaults /usr/local/lib:/lib:/usr/lib follow the
    /// runtime's folders (setting the variable replaces dyld's built-in fallback list).
    /// PATH gets runtime.binDirectory prepended.
    /// Then settings.environment, then `extra`, override everything (later wins).
    public static func make(bottle: Bottle, runtime: WineRuntime,
                            base: [String: String], extra: [String: String] = [:]) -> [String: String]
    public static func dllOverridesValue(for settings: BottleSettings) -> String?
}

public final class WineLauncher: @unchecked Sendable {
    public init(store: BottleStore, discovery: RuntimeDiscovery = RuntimeDiscovery(),
                runner: ProcessRunner = ProcessRunner())
    /// bottle.runtimeID → discovery.runtime(id:), else discovery.defaultRuntime(); throws
    /// .runtimeNotFound / .noRuntimeInstalled.
    public func runtime(for bottle: Bottle) throws -> WineRuntime
    /// Spec for `wine <args>` in this bottle (pure apart from runtime lookup). Like
    /// wineserverSpec, throws .unsupported via checkHostCanRun on Apple Silicon without Rosetta 2
    /// when the wine binary has no arm64 slice (instead of "Bad CPU type in executable").
    public func spec(bottle: Bottle, wineArguments: [String], extraEnvironment: [String: String] = [:],
                     currentDirectory: URL? = nil) throws -> ProcessSpec
    public static var isRosettaMissing: Bool { get }
    public static func checkHostCanRun(_ runtime: WineRuntime) throws
    /// `wineboot --init`, then applies RegistryCommand.commands(for:). Waits. Logs to logFile(…).
    /// Throws .unsupported for a win32 bottle on macOS.
    public func initializePrefix(_ bottle: Bottle) async throws
    /// Re-applies registry settings after a settings change (prefix must exist).
    public func applySettings(_ bottle: Bottle) async throws
    /// Launches a program without waiting. `program` may be a host path or a Windows path
    /// (converted with PathMapper; throws .programNotFound if the host file does not exist).
    /// If the file is outside drive_c and the bottle has no drive Z: (isolated from Mac files),
    /// it is first copied into C:\\users\\Public\\Downloads\\Decanter (stagedProgramURL) and the copy runs.
    /// Wine arguments by extension (case-insensitive):
    ///   .exe (and anything else) → [hostPath] + arguments
    ///   .msi → ["msiexec", "/i", PathMapper.windowsPath(forHostURL:)] + arguments
    ///   .bat/.cmd → ["cmd", "/c", PathMapper.windowsPath(forHostURL:)] + arguments
    ///   .lnk → ["start", "/unix", hostPath] + arguments
    /// msiexec and cmd read a leading "/" as a switch, hence the Windows path ("C:\\…" inside
    /// drive_c, otherwise "Z:\\…", which relies on drive Z: — guaranteed by the staging above).
    /// currentDirectory = the program's folder. Runs initializePrefix first if !bottle.isInitialized.
    @discardableResult
    public func launch(bottle: Bottle, program: String, arguments: [String] = [],
                       environment: [String: String] = [:]) async throws -> Process
    /// Like launch but waits and returns the result (used for installers and the CLI --wait).
    public func runAndWait(bottle: Bottle, program: String, arguments: [String] = [],
                           environment: [String: String] = [:]) async throws -> ProcessResult
    /// Built-in Wine tools: "winecfg", "regedit", "taskmgr", "control", "cmd", "explorer",
    /// "uninstaller", "notepad". Spawns without waiting.
    @discardableResult
    public func openTool(_ tool: WineTool, in bottle: Bottle) async throws -> Process
    /// `wineserver -k` for the bottle (waits).
    public func killAll(in bottle: Bottle) async throws
    /// <logsRoot>/<bottle dir name>-<yyyyMMdd-HHmmss>.log
    public func logFile(for bottle: Bottle, label: String) -> URL
}

public enum WineTool: String, CaseIterable, Sendable {
    case winecfg, regedit, taskmgr, control, cmd, explorer, uninstaller, notepad
    public var displayName: String { get }
    public var wineArguments: [String] { get }   // e.g. ["winecfg"]; cmd → ["start", "cmd"]; uninstaller → ["uninstaller"]
}
```

## Programs/

```swift
public enum PEMachine: String, Sendable { case i386, amd64, arm64, unknown }
public enum PESubsystem: String, Sendable { case gui, console, other }

/// Minimal PE/COFF header reader. Pure; reads only the first 4 KiB.
public struct PEFile: Sendable {
    public var machine: PEMachine
    public var subsystem: PESubsystem
    public var is64Bit: Bool          // PE32+ optional header magic 0x20b
    public init(data: Data) throws    // throws DecanterError.invalidFile
    public init(url: URL) throws
}

/// Minimal MS-SHLLINK (.lnk) reader: extracts the target path. Pure.
public struct ShellLink: Sendable {
    public var targetPath: String?        // LinkInfo LocalBasePath (+ CommonPathSuffix) or IDList-derived
    public var arguments: String?         // StringData COMMAND_LINE_ARGUMENTS
    public var workingDirectory: String?  // StringData WORKING_DIR
    public var name: String?              // StringData NAME_STRING
    public init(data: Data) throws        // validates header size 0x4C and CLSID
    public init(url: URL) throws
}

public struct DiscoveredProgram: Hashable, Identifiable, Sendable {
    public var id: String { windowsPath.lowercased() }
    public var name: String          // shortcut name or exe name without extension
    public var windowsPath: String   // "C:\\..."
    public var hostURL: URL
    public var source: Source
    public enum Source: String, Sendable { case startMenu, programFiles }
}

public struct ProgramScanner: Sendable {
    public init()
    /// Start Menu shortcuts (ProgramData + every users/*/AppData/Roaming/... Start Menu/Programs,
    /// recursively) resolved through ShellLink → only targets that end in .exe and exist; then
    /// .exe files directly or one level deep under Program Files / Program Files (x86) /<vendor>/<app>
    /// (max depth 3), excluding names matching unins*, uninstall*, *setup*, *crash*, *update*,
    /// *helper*, vcredist*, dxsetup*. De-duplicated by windowsPath (case-insensitive), shortcuts win.
    /// Sorted by name. Never throws; missing folders are skipped.
    public func scan(bottle: Bottle) -> [DiscoveredProgram]
}
```

## Integration/

```swift
public struct Winetricks: Sendable {
    public init(paths: DecanterPaths = .default, launcher: WineLauncher)
    /// Homebrew `winetricks` on PATH or /opt/homebrew/bin, /usr/local/bin; else paths.toolsRoot/winetricks.
    public func locate() -> URL?
    /// Downloads https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks to
    /// toolsRoot/winetricks and chmods 755. Returns it.
    public func installScript() async throws -> URL
    /// Runs `winetricks -q <verbs>` with the bottle's environment plus WINE=<wineBinary>,
    /// WINESERVER=<wineserverBinary>, PATH = runtime bin : /opt/homebrew/bin : /usr/local/bin :
    /// inherited PATH (so cabextract etc. are found when the app starts from Finder). Waits; logs.
    /// Locates or installs the script first. Throws .unsupported ("brew install cabextract")
    /// when cabextract is missing and a verb other than a settings verb is requested.
    public func run(verbs: [String], in bottle: Bottle) async throws -> ProcessResult
    /// Curated common verbs for the UI.
    public static let commonVerbs: [WinetricksVerb]
}
public struct WinetricksVerb: Hashable, Identifiable, Sendable {
    public var id: String       // e.g. "vcrun2022"
    public var title: String
    public var category: String // "Runtimes", "Fonts", "DirectX", "Settings"
}

/// Creates a double-clickable macOS .app that launches one program in one bottle.
public struct ShortcutBuilder: Sendable {
    public init(launcher: WineLauncher)
    /// Pure: contents of Contents/MacOS/<exec> — a `#!/bin/sh` script that exports the spec's
    /// environment variables that differ from a minimal login env (WINE*, DYLD_*, MTL_*, DXVK_*,
    /// PATH and any custom ones), cds into currentDirectory and `exec`s the command line.
    public static func launcherScript(for spec: ProcessSpec) -> String
    /// Pure: Info.plist XML (CFBundleIdentifier "org.decanter.shortcut.<sanitized>",
    /// CFBundleName, CFBundleExecutable "launcher", CFBundlePackageType APPL, LSUIElement false).
    public static func infoPlist(name: String, identifierSuffix: String) -> String
    /// Writes <directory>/<name>.app (default directory ~/Applications/Decanter). Overwrites.
    public func createShortcut(name: String, bottle: Bottle, program: PinnedProgram,
                               in directory: URL? = nil) throws -> URL
}

/// A JSON installer recipe. The built-in ones are JSON string literals in BundledRecipes.
public struct Recipe: Codable, Hashable, Identifiable, Sendable {
    public var id: String              // "steam"
    public var name: String            // "Steam"
    public var summary: String
    public var settings: BottleSettings?   // applied to a newly created bottle
    public var winetricks: [String]        // verbs run before the installer
    public var installer: Installer?
    public var launchPath: String?         // Windows path pinned afterwards, e.g. "C:\\Program Files (x86)\\Steam\\steam.exe"
    public var notes: String?
    public struct Installer: Codable, Hashable, Sendable {
        public var url: URL
        public var fileName: String
        public var sha256: String?
        public var arguments: [String]
    }
    /// All built-in recipes (BundledRecipes), sorted by name. Never throws; skips bad entries.
    /// Does not use Bundle.module.
    public static func bundled() -> [Recipe]
}

public struct RecipeRunner: Sendable {
    public init(store: BottleStore, launcher: WineLauncher, winetricks: Winetricks,
                downloader: Downloader = Downloader())
    /// Creates (or reuses, if `existing` is given) a bottle, initializes the prefix, applies
    /// settings, runs winetricks verbs, downloads the installer into the bottle's
    /// C:\\users\\Public\\Downloads\\Decanter\\<recipe id>\\ and runs it (waits), pins launchPath
    /// if it exists afterwards, saves and returns the bottle. Reports human-readable steps.
    public func run(_ recipe: Recipe, bottleName: String, existing: Bottle? = nil,
                    status: (@Sendable (String) -> Void)? = nil) async throws -> Bottle
}
```

Bundled recipes (Sources/DecanterCore/Integration/BundledRecipes.swift): `steam`
(installer `https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe`, args ["/S"],
winetricks [], settings win10 + msync, launchPath `C:\Program Files (x86)\Steam\steam.exe`),
`epic-games` (`https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncherInstaller.msi`,
args ["/qn"], launchPath `C:\Program Files (x86)\Epic Games\Launcher\Portal\Binaries\Win64\EpicGamesLauncher.exe`),
`gog-galaxy` (no installer URL pinned — `installer: null`, notes tell the user to run the
installer they downloaded), `notepad-plus-plus`
(`https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.7.1/npp.8.7.1.Installer.x64.exe`,
args ["/S"], launchPath `C:\Program Files\Notepad++\notepad++.exe`). No sha256 (vendors rotate them).

## CLI (`decanter`)

Hand-rolled parser; `decanter help` / `--help` / no args prints usage; unknown command → usage on
stderr, exit 64. Errors print `error: <localizedDescription>` to stderr, exit 1.
Async work runs inside a top-level `@main struct DecanterCLI { static func main() async }`.

```
decanter runtimes [list]                 table: id, name, version, kind, D3DMetal, (default *)
decanter runtimes available              RuntimeCatalog.fetchReleases()
decanter runtimes install <release-id> [--allow-unverified]
                                         with a textual progress bar; refuses builds without a
                                         published SHA-256 unless --allow-unverified
decanter runtimes add <path> [--name N]  adds a custom runtime to preferences
decanter runtimes default <runtime-id>
decanter runtimes remove <runtime-id>    managed: uninstall; custom: drop from prefs
decanter bottles [list]
decanter bottles create <name> [--runtime ID] [--windows win10] [--arch win64|win32 (win32: not on macOS)]
                                         [--graphics wined3d|dxvk|d3dmetal] [--no-init]
decanter bottles delete <name> [--yes]   asks y/N on a TTY unless --yes
decanter bottles info <name>             settings, paths, pinned programs
decanter bottles set <name> key=value…   keys: windows, arch, graphics, esync, msync, retina,
                                         hud, dxvk-async, debug, env.NAME, dll.NAME, runtime
decanter bottles rename <name> <new>
decanter bottles duplicate <name> <new>
decanter run <bottle> <program> [--wait] [-- args…]
decanter install <bottle> <installer>    = run --wait
decanter programs <bottle> [--pin <windows-path> [--name N]]  lists ProgramScanner results + pinned
decanter tool <bottle> <winecfg|regedit|taskmgr|control|cmd|explorer|uninstaller|notepad>
decanter winetricks <bottle> <verb>…
decanter kill <bottle>
decanter shortcut <bottle> <pinned-name-or-windows-path> [--name N] [--dir DIR]
decanter recipes [list]
decanter recipes run <recipe-id> [--bottle NAME]
decanter paths                           prints DecanterPaths
decanter version
```

## App (`DecanterApp`, macOS only)

SwiftUI `@main struct DecanterApp: App`, `NavigationSplitView`:
* Sidebar: bottles (context menu: rename, duplicate, delete, reveal in Finder, kill all), "+" sheet
  to create (name, runtime picker, Windows version, graphics, recipe optional).
* Detail: header (name, runtime, state, Run… button using `.fileImporter` for exe/msi/bat/lnk),
  pinned programs grid (click to launch; context menu: unpin, create Mac shortcut, show in Finder),
  "Installed programs" list from ProgramScanner with Pin buttons, a Settings tab (Form bound to
  BottleSettings; Save applies via `launcher.applySettings`), Tools menu (WineTool + Winetricks sheet
  with commonVerbs checklist + free-text), and a Logs tab listing log files.
* Drag-and-drop of .exe/.msi onto the detail view launches in that bottle.
* `onOpenURL` / document types: opening an .exe/.msi from Finder shows a bottle chooser sheet.
* Settings scene: Runtimes (installed list with default picker, Available tab driven by
  RuntimeCatalog with Install buttons + progress, "Add Wine folder…").
* A first-run sheet when `RuntimeDiscovery().discover()` is empty that offers to install the
  newest stable runtime.
* State lives in `@MainActor final class AppModel: ObservableObject`; long work in `Task {}` with
  errors surfaced through an `.alert`.
* scripts/build-app.sh: `swift build -c release --product DecanterApp`, then assembles
  `build/Decanter.app` (Contents/MacOS/Decanter, Contents/Info.plist with CFBundleDocumentTypes for
  exe/msi/bat/lnk, LSMinimumSystemVersion 13.0, NSHighResolutionCapable), copies the
  `decanter` CLI into Contents/Helpers (standard place for nested code; the .pkg postinstall links
  it as /usr/local/bin/decanter), ad-hoc signs the CLI first and then the app
  (`codesign --force -s -`). No resource bundle: recipes are compiled in.

## Licensing notes (for README)

* Decanter: MIT. Wine: LGPL-2.1+, downloaded at runtime from Gcenx/macOS_Wine_builds, not vendored.
* D3DMetal / Game Porting Toolkit is Apple-licensed: never downloaded or redistributed by Decanter;
  users point Decanter at their own GPTK install.
* Winetricks: LGPL, downloaded at runtime.
