import Foundation

/// Builds `wine reg` argument lists. Pure.
public enum RegistryCommand {
    public static let wineKey = "HKCU\\Software\\Wine"
    public static let macDriverKey = "HKCU\\Software\\Wine\\Mac Driver"

    /// ["reg", "add", key, "/v", value, "/t", type, "/d", data, "/f"]
    public static func add(key: String, value: String, type: String = "REG_SZ", data: String) -> [String] {
        ["reg", "add", key, "/v", value, "/t", type, "/d", data, "/f"]
    }

    /// ["reg", "delete", key, "/v", value, "/f"]
    public static func delete(key: String, value: String) -> [String] {
        ["reg", "delete", key, "/v", value, "/f"]
    }

    /// All `reg` invocations needed to apply settings: the Windows version
    /// (HKCU\Software\Wine "Version") and RetinaMode y/n (HKCU\Software\Wine\Mac Driver).
    public static func commands(for settings: BottleSettings) -> [[String]] {
        [
            add(key: wineKey, value: "Version", data: settings.windowsVersion.rawValue),
            add(key: macDriverKey, value: "RetinaMode", data: settings.retinaMode ? "y" : "n"),
        ]
    }
}
