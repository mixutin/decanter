import Foundation

/// Composes the environment for a bottle. Pure.
public enum WineEnvironment {
    /// Fallback PATH when `base` has none.
    static let defaultPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// dyld's own DYLD_FALLBACK_LIBRARY_PATH default (without $HOME/lib), kept after the
    /// runtime's library folders when the parent environment does not set the variable.
    static let defaultDyldFallbackLibraryPath = ["/usr/local/lib", "/lib", "/usr/lib"]

    /// DLL override key used for DXVK.
    static let dxvkOverrideKey = "d3d9,d3d10core,d3d11,dxgi"
    /// DLL override key used for D3DMetal.
    static let d3dmetalOverrideKey = "dxgi,d3d11,d3d12"
    /// Disables winemenubuilder, which otherwise writes Mac app bundles and file associations
    /// for Windows programs into ~/Applications and ~/Library (outside the bottle).
    static let menubuilderOverrideKey = "winemenubuilder.exe"
    static let menubuilderOverrideEntry = "winemenubuilder.exe=d"

    /// Exact variable names passed on from Decanter's own environment to bottles that are not
    /// `.open`.
    static let inheritedVariableNames: Set<String> = [
        "PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR", "TERM", "DISPLAY",
        "__CF_USER_TEXT_ENCODING", "DYLD_FALLBACK_LIBRARY_PATH",
    ]
    /// Name prefixes passed on as well (locale, Wine / graphics tuning).
    static let inheritedVariablePrefixes = ["LC_", "WINE", "MTL_", "DXVK_", "MVK_"]

    /// The environment a bottle's processes start from. `.open` bottles get Decanter's whole
    /// environment (stock behaviour). Every other bottle gets only an allow-list
    /// (`inheritedVariableNames` / `inheritedVariablePrefixes`): when the CLI runs from a
    /// terminal, its environment holds things like SSH_AUTH_SOCK, GITHUB_TOKEN or AWS keys that a
    /// Windows program could otherwise read and send out.
    public static func baseEnvironment(for bottle: Bottle,
                                       from environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        guard bottle.settings.isolation != .open else { return environment }
        return filteredBase(environment)
    }

    /// Pure: the allow-listed part of `environment`.
    public static func filteredBase(_ environment: [String: String]) -> [String: String] {
        environment.filter { key, _ in
            inheritedVariableNames.contains(key) || inheritedVariablePrefixes.contains { key.hasPrefix($0) }
        }
    }

    /// `base` (normally `baseEnvironment(for:)`) + Wine variables, then
    /// settings.environment, then `extra` (later wins).
    ///
    /// Variables that Decanter controls (WINEARCH, WINEMSYNC, WINEESYNC, MTL_HUD_ENABLED,
    /// DXVK_ASYNC, WINEDLLOVERRIDES, WINED3DMETAL) are removed from `base` when the bottle's
    /// settings do not ask for them, so the result is deterministic.
    public static func make(bottle: Bottle, runtime: WineRuntime,
                            base: [String: String], extra: [String: String] = [:]) -> [String: String] {
        let settings = bottle.settings
        var env = base

        env["WINEPREFIX"] = bottle.prefixURL.path
        env["WINEDEBUG"] = settings.wineDebug

        if settings.arch == .win32 {
            env["WINEARCH"] = "win32"
        } else {
            env.removeValue(forKey: "WINEARCH")
        }

        if settings.msync {
            env["WINEMSYNC"] = "1"
        } else {
            env.removeValue(forKey: "WINEMSYNC")
        }
        if settings.esync {
            env["WINEESYNC"] = "1"
        } else {
            env.removeValue(forKey: "WINEESYNC")
        }

        if settings.metalHUD {
            env["MTL_HUD_ENABLED"] = "1"
        } else {
            env.removeValue(forKey: "MTL_HUD_ENABLED")
        }

        if settings.graphics == .dxvk && settings.dxvkAsync {
            env["DXVK_ASYNC"] = "1"
        } else {
            env.removeValue(forKey: "DXVK_ASYNC")
        }

        if settings.graphics == .d3dmetal {
            env["WINED3DMETAL"] = "1"
        } else {
            env.removeValue(forKey: "WINED3DMETAL")
        }

        if let overrides = dllOverridesValue(for: settings) {
            env["WINEDLLOVERRIDES"] = overrides
        } else {
            env.removeValue(forKey: "WINEDLLOVERRIDES")
        }

        var libraryPaths = runtime.libraryDirectories.map { $0.path }
        if let existing = base["DYLD_FALLBACK_LIBRARY_PATH"], !existing.isEmpty {
            libraryPaths.append(existing)
        } else if !libraryPaths.isEmpty {
            // Setting the variable replaces dyld's built-in fallback list, which Wine relies on
            // to dlopen system / Homebrew libraries by bare name. Keep it after the runtime's.
            libraryPaths += defaultDyldFallbackLibraryPath
        }
        if !libraryPaths.isEmpty {
            env["DYLD_FALLBACK_LIBRARY_PATH"] = libraryPaths.joined(separator: ":")
        }

        let existingPath: String
        if let path = base["PATH"], !path.isEmpty {
            existingPath = path
        } else {
            existingPath = defaultPath
        }
        env["PATH"] = runtime.binDirectory.path + ":" + existingPath

        for (key, value) in settings.environment {
            env[key] = value
        }
        for (key, value) in extra {
            env[key] = value
        }
        if settings.isolation != .open {
            // Custom environment variables must not switch winemenubuilder back on.
            env["WINEDLLOVERRIDES"] = enforcingMenubuilderOff(env["WINEDLLOVERRIDES"])
        }
        return env
    }

    /// `value` with every entry that mentions winemenubuilder (other than the disabling one)
    /// removed and "winemenubuilder.exe=d" appended when it is not already there.
    static func enforcingMenubuilderOff(_ value: String?) -> String {
        guard let value = value, !value.isEmpty else { return menubuilderOverrideEntry }
        let entries = value.split(separator: ";", omittingEmptySubsequences: true).map(String.init)
        var kept = entries.filter { entry in
            entry == menubuilderOverrideEntry || !entry.lowercased().contains("winemenubuilder")
        }
        if !kept.contains(menubuilderOverrideEntry) {
            kept.append(menubuilderOverrideEntry)
        }
        return kept.joined(separator: ";")
    }

    /// WINEDLLOVERRIDES value: the graphics backend's entry (dxvk / d3dmetal) plus
    /// settings.dllOverrides (which win on identical keys), plus "winemenubuilder.exe=d" when the
    /// bottle is not `.open` (wins over everything), as "key=value" entries sorted by key and
    /// joined by ";". nil when there is nothing to override.
    public static func dllOverridesValue(for settings: BottleSettings) -> String? {
        var entries: [String: String] = [:]
        switch settings.graphics {
        case .dxvk:
            entries[dxvkOverrideKey] = "n,b"
        case .d3dmetal:
            entries[d3dmetalOverrideKey] = "n,b"
        case .wined3d:
            break
        }
        for (key, value) in settings.dllOverrides {
            entries[key] = value
        }
        if settings.isolation != .open {
            entries[menubuilderOverrideKey] = "d"
        }
        if entries.isEmpty { return nil }
        return entries.keys.sorted()
            .map { key in "\(key)=\(entries[key] ?? "")" }
            .joined(separator: ";")
    }
}

extension PrefixArch {
    /// False for `.win32` on macOS: every Wine build that runs on current macOS is 64-bit only
    /// and uses WoW64 mode, which refuses WINEARCH=win32. A 64-bit bottle runs 32-bit programs.
    public var isSupportedOnThisHost: Bool {
        #if os(macOS)
        return self == .win64
        #else
        return true
        #endif
    }

    public static let win32UnsupportedMessage =
        "32-bit bottles are not supported by the Wine builds that run on macOS (they use WoW64 mode). "
        + "Use a 64-bit bottle: it runs 32-bit Windows programs too."
}
