# Decanter

**Run Windows programs on your Mac. Free and open source.**

Decanter is a native macOS app and command-line tool for managing [Wine](https://www.winehq.org/).
Each Windows program gets its own **bottle**: an isolated Wine prefix with its own Windows version,
graphics backend and settings. You can install software into a bottle, pin its programs and launch
them from the app, or create a double-clickable Mac shortcut for any of them.

> Decanter is an independent project. It is not affiliated with or endorsed by CodeWeavers,
> WineHQ or Apple, and it contains no code from commercial Wine products.

## Features

- **Bottles**: create, rename, duplicate and delete isolated Wine prefixes, each with its own settings.
- **Runtime manager**: finds Wine you already have (Wine `.app` bundles, Homebrew, Game Porting
  Toolkit) and downloads and installs open-source macOS Wine builds with one click.
- **Graphics backends**: WineD3D, DXVK (on MoltenVK), or D3DMetal if you have Apple's Game
  Porting Toolkit installed.
- **Per-bottle settings**: Windows version, Retina mode, MSync/ESync, Metal HUD, DLL overrides, env vars.
- **Program discovery**: reads Start Menu shortcuts (`.lnk`) and `Program Files` to list installed apps.
- **Run anything**: drag an `.exe`, `.msi`, `.bat` or `.lnk` onto a bottle, or open it from Finder.
- **Winetricks**: one-click common components (Visual C++ runtimes, .NET, fonts, DirectX bits).
- **Recipes**: JSON install recipes (Steam, Epic Games Launcher, Notepad++…) that create a tuned
  bottle, install dependencies, and run the installer.
- **Mac shortcuts**: generates a small `.app` in `~/Applications/Decanter` that launches a program
  directly.
- **CLI**: everything the app does, scriptable with `decanter`.

## Install

Download the latest release from the [Releases page](https://github.com/mixutin/decanter/releases):

- **`Decanter-<version>.pkg`**: installer. Puts `Decanter.app` in `/Applications` and the
  `decanter` command-line tool in `/usr/local/bin`.
- **`Decanter-<version>.dmg`**: open it and drag Decanter to Applications.
- **`Decanter-<version>.zip`**: just the app.

Every push to `main` also produces development builds, attached to that run on the
[Actions page](https://github.com/mixutin/decanter/actions).

Builds are not notarized by Apple unless signing secrets are configured, so the first time you
open the app, macOS may say it can't verify it. Right-click Decanter.app and choose **Open**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/Decanter.app
```

### Releasing

Push a tag such as `v0.2.0` (or run the **Release** workflow by hand). GitHub Actions tests, builds,
and publishes the `.pkg`, `.dmg`, `.zip` and `SHA256SUMS.txt` as a GitHub Release. To package
locally: `VERSION=0.2.0 ./scripts/package.sh` (outputs land in `build/dist/`).

## Requirements

- macOS 13 Ventura or later (Apple Silicon needs Rosetta 2: `softwareupdate --install-rosetta`)
- Xcode 15 / Swift 5.9 or later to build

## Build

```bash
git clone https://github.com/mixutin/decanter && cd decanter
```

```bash
./scripts/build-app.sh
```

```bash
open build/Decanter.app
```

Or run it directly during development:

```bash
swift run DecanterApp
```

The CLI:

```bash
swift build -c release --product decanter
```

## Quick start (CLI)

```bash
decanter runtimes available
```

```bash
decanter runtimes install wine-stable-10.0
```

Builds without a published SHA-256 checksum are refused, because Decanter cannot verify them
(`decanter runtimes available` shows which are verified). `--allow-unverified` overrides this.

```bash
decanter bottles create Games --windows win10
```

```bash
decanter install Games ~/Downloads/SteamSetup.exe
```

```bash
decanter programs Games
```

```bash
decanter run Games "C:\Program Files (x86)\Steam\steam.exe"
```

Run `decanter help` for every command.

## Where things live

| What | Where |
| --- | --- |
| Bottles | `~/Library/Application Support/Decanter/Bottles/<name>/` (`bottle.json` + `prefix/`) |
| Managed Wine runtimes | `~/Library/Application Support/Decanter/Runtimes/` |
| Logs | `~/Library/Application Support/Decanter/Logs/` |
| Mac shortcuts | `~/Applications/Decanter/` |

Set `DECANTER_HOME` to use a different root.

## Graphics backends

| Backend | Needs | Good for |
| --- | --- | --- |
| WineD3D | nothing | older and 2D games, general apps |
| DXVK | DXVK DLLs in the bottle (`decanter winetricks <bottle> dxvk`) and a runtime with MoltenVK | D3D9 to D3D11 games |
| D3DMetal | your own Game Porting Toolkit install | D3D11/D3D12 games |

Decanter never downloads or redistributes D3DMetal. Point Decanter at your own copy of Apple's
Game Porting Toolkit (it is found automatically in `/usr/local/opt/game-porting-toolkit`, or add
it with `decanter runtimes add <path>`).

## Project layout

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). In short:

- `Sources/DecanterCore`: everything that isn't UI (bottles, runtimes, launching, scanning, recipes). Builds on macOS and Linux.
- `Sources/decanter`: the CLI.
- `Sources/DecanterApp`: the SwiftUI app (macOS only).
- `Tests/DecanterCoreTests`: unit tests (`swift test`), runnable on Linux.

## Contributing recipes

Recipes are JSON documents embedded in `Sources/DecanterCore/Integration/BundledRecipes.swift`
(compiled in, so the app and the CLI always find them). Copy an existing entry, set the installer
URL (HTTPS only), the Winetricks verbs and the bottle settings it needs, and open a pull request.

## Licenses

- Decanter: MIT (see `LICENSE`).
- Wine: LGPL-2.1-or-later. Decanter downloads prebuilt open-source macOS builds from
  [Gcenx/macOS_Wine_builds](https://github.com/Gcenx/macOS_Wine_builds) when you ask it to. It does not bundle them.
- Winetricks: LGPL-2.1-or-later, downloaded on first use if it is not already installed.
- D3DMetal / Game Porting Toolkit: Apple's license. Not distributed by Decanter.
