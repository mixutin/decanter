import Foundation

/// The installer recipes that ship with Decanter, embedded as JSON source text.
///
/// They are compiled in rather than loaded from a SwiftPM resource bundle: `Bundle.module`
/// stops the process when its bundle is not next to the executable (for example the CLI
/// started through the /usr/local/bin symlink the installer creates), so a lookup could
/// crash instead of returning no recipes. To add a recipe, append its JSON here; every entry
/// is decoded and validated with `Recipe.decode` (see RecipeTests); an entry whose installer is
/// not an `https://` URL is dropped by `Recipe.bundled()`.
enum BundledRecipes {
    static let json: [String] = [
        // epic-games
        #"""
        {
          "id": "epic-games",
          "name": "Epic Games Launcher",
          "summary": "Epic Games' store and launcher.",
          "settings": {
            "windowsVersion": "win10",
            "msync": true
          },
          "winetricks": [],
          "installer": {
            "url": "https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncherInstaller.msi",
            "fileName": "EpicGamesLauncherInstaller.msi",
            "arguments": ["/qn"]
          },
          "launchPath": "C:\\Program Files (x86)\\Epic Games\\Launcher\\Portal\\Binaries\\Win64\\EpicGamesLauncher.exe",
          "notes": "Downloaded from Epic's official server."
        }
        """#,
        // gog-galaxy
        #"""
        {
          "id": "gog-galaxy",
          "name": "GOG Galaxy",
          "summary": "GOG's game launcher.",
          "settings": {
            "windowsVersion": "win10",
            "msync": true
          },
          "winetricks": [],
          "installer": null,
          "launchPath": "C:\\Program Files (x86)\\GOG Galaxy\\GalaxyClient.exe",
          "notes": "GOG does not publish a stable direct download link. Download the GOG Galaxy installer from gog.com yourself, then run it in this bottle with Run… (or `decanter install <bottle> <installer>`)."
        }
        """#,
        // notepad-plus-plus
        #"""
        {
          "id": "notepad-plus-plus",
          "name": "Notepad++",
          "summary": "Free source code editor.",
          "settings": {
            "windowsVersion": "win10"
          },
          "winetricks": [],
          "installer": {
            "url": "https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.7.1/npp.8.7.1.Installer.x64.exe",
            "fileName": "npp.8.7.1.Installer.x64.exe",
            "arguments": ["/S"]
          },
          "launchPath": "C:\\Program Files\\Notepad++\\notepad++.exe",
          "notes": "Downloaded from the official Notepad++ GitHub releases."
        }
        """#,
        // steam
        #"""
        {
          "id": "steam",
          "name": "Steam",
          "summary": "Valve's game store and launcher for Windows games.",
          "settings": {
            "windowsVersion": "win10",
            "msync": true
          },
          "winetricks": [],
          "installer": {
            "url": "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe",
            "fileName": "SteamSetup.exe",
            "arguments": ["/S"]
          },
          "launchPath": "C:\\Program Files (x86)\\Steam\\steam.exe",
          "notes": "Downloaded from Valve's official server. If the store window stays black, try the D3DMetal or DXVK graphics backend in the bottle settings."
        }
        """#,
    ]
}
