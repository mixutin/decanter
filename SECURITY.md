# Security

Decanter runs Windows programs, and some Windows programs are malware. This document says exactly
what Decanter does to keep a program inside the bottle you run it in, what it does **not**
protect against, and how to check it yourself. No tool can promise that a Mac can never be
infected; Decanter aims to make it hard, and to be honest about the gaps.

## Wine on its own is not a security boundary

Stock Wine gives Windows programs the same access to your Mac as any app you run:

- drive `Z:` is your whole disk (`/`);
- the Windows `Desktop`, `Documents`, `Downloads`, `Music`, `Pictures` and `Videos` folders inside
  the bottle are links to your real Mac folders;
- `winemenubuilder` writes Mac app bundles and file associations for things a program installs;
- Windows code can bypass Wine and make macOS system calls directly, so hiding drives is not
  enough on its own.

Decanter adds containment on top of Wine. Each bottle has an **isolation level**.

## Isolation levels

| Level | What it means |
| --- | --- |
| **Sandboxed** (default) | Sealed prefix **and** every Wine process runs under the macOS sandbox. |
| **Sealed** | Sealed prefix only, no macOS sandbox. A compatibility fallback; the app and CLI warn. |
| **Open** | Stock Wine. The app and CLI show a strong warning and ask for confirmation. |

New bottles are sandboxed, and bottles created by older versions of Decanter (which have no
isolation setting) are treated as sandboxed too. An unknown value in `bottle.json` also falls back to
sandboxed.

### Sealed prefix (sandboxed and sealed bottles)

Before a bottle's first use (after `wineboot --init`) and again before **every** launch, Decanter
seals the prefix:

- `drive_c`, `drive_c/users` and `dosdevices` must be real folders. A link in their place is
  replaced by an empty folder, wherever it points (even inside the bottle).
- every entry in `prefix/dosdevices` whose target is outside the prefix is removed (drive `Z:`,
  any other drive letter, and device entries such as `com1` that point into `/dev`); `c:` is kept,
  or pointed back at `../drive_c`;
- every symbolic link under `drive_c/users` (up to six folders deep) that points outside the prefix
  (Desktop, Documents, Downloads, AppData folders, …) is replaced by an empty real folder. Only the
  link is removed; the Mac folder it pointed to is never touched;
- `winemenubuilder.exe` is disabled (`WINEDLLOVERRIDES=winemenubuilder.exe=d`), so programs
  cannot add entries to `~/Applications` or change file associations. Custom environment
  variables cannot switch it back on.

Sealing is idempotent, so a program that re-creates a link is undone at the next launch. Links
elsewhere in the prefix are not removed; Decanter's own code does not follow them (next section).

### What Decanter itself does with a bottle's files

Decanter is not sandboxed, and everything inside a prefix can be changed by the programs in it.
So:

- **Writes, deletes and sealing go through folder descriptors.** Decanter opens each folder below
  the bottle with `O_NOFOLLOW` and creates, renames and deletes files relative to it (`openat`
  with `O_CREAT | O_EXCL | O_NOFOLLOW`, `renameat`, `unlinkat`). A link planted in the bottle, or a
  folder swapped for a link while Decanter works, cannot redirect these writes or deletes into
  your own files elsewhere on your Mac. This covers copying a program into
  `C:\users\Public\Downloads\Decanter`, recipe installers, Winetricks, sealing, and duplicating a
  bottle (links are copied as links; FIFOs and devices are skipped). Decanter stops a bottle's
  programs before duplicating it. Whether a link points outside the bottle is still decided from
  its path, so a program that races the sealer could at worst make it keep a link one launch longer.
- **Decanter copies only files you chose.** A file from outside a sealed or sandboxed bottle is
  copied into it only when you picked it (Run…, drag and drop, a path on the command line), it is
  a regular file and it is not inside the bottle folder. Programs found in the bottle (Start Menu
  shortcuts, Program Files, pinned programs, recipe launch paths) are started by their Windows
  path and must resolve to a file on drive `C:`; otherwise Decanter refuses. So a shortcut or link
  in the bottle cannot make Decanter copy a private file (an SSH key, a keychain) into it.
- **Reading shortcuts and executables:** only regular files are read, without blocking (a FIFO or
  device planted as a `.lnk` is skipped), and the number of files scanned is capped.
- **"Open C: Drive"** only shows the folder in a Finder window after sealing; Decanter never asks
  macOS to *open* a path from a bottle (which could launch an app bundle the program wrote).
- **Output** from programs is shown with control characters escaped in the CLI (no terminal escape
  sequences), kept to the last 1 MiB in memory, and logged up to 32 MiB per log in the app. When
  you start a program with `decanter run` (without `--wait`), the program writes to its log file
  directly and that log is not size-limited.

### macOS sandbox (sandboxed bottles)

Every Wine process Decanter starts for a sandboxed bottle (`wineboot`, `reg`, programs, built-in
tools, `wineserver -k`, Winetricks, Mac shortcuts) runs as
`/usr/bin/sandbox-exec -f <profile> <wine> …`. Child processes inherit the sandbox. The profile is
generated before each launch and stored at
`~/Library/Application Support/Decanter/Sandbox/<bottle-id>.sb`, outside the bottle, so nothing
running in the bottle can change it. Processes start with a reduced environment: only `PATH`,
`HOME`, `USER`, `LANG`/`LC_*`, `TMPDIR`, `TERM`, Wine/graphics variables and the bottle's own
variables are passed on, never `SSH_AUTH_SOCK`, API tokens or other secrets from your shell. The
profile enforces:

- **Writes** only inside the bottle's prefix, the temporary folders `/private/tmp` and
  `/private/var/folders`, and a few devices (`/dev/null`, `/dev/tty`, …; not other terminals). Not
  the bottle folder itself (so `bottle.json`, which holds the isolation setting, cannot be edited
  from inside), not your home folder, not Decanter's data, not `~/Library/LaunchAgents`. In Wine's
  shared server folder (`/private/tmp/.wine-<uid>`) only the bottle's own server directory is
  writable. **No hard links** can be created (a hard link to a home-folder file inside the prefix
  would expose it).
- **Reading file contents and extended attributes** is denied in your home folder (also when it is
  named through `/System/Volumes/Data` or in a different letter case) and on external volumes
  (`/Volumes`), except for the prefix, the Wine runtime, `~/Library/Fonts` and folders you
  explicitly share. Shared folders are **read-only** and not mapped as Windows drives. Decanter
  refuses to share `/`, your home folder or a folder that contains it, or Decanter's own data, and
  asks before sharing folders that hold credentials (`~/Library`, `~/.ssh`, `~/.gnupg`, …).
  Listing names and sizes (file metadata) stays allowed everywhere, because Wine needs
  `stat`/`realpath`.
- **Starting programs:** nothing can be started from the prefix, the temporary folders, your home
  folder or external volumes, except the Wine runtime itself (and the Winetricks script Decanter
  stages). So a program cannot write a Mac binary, or a copy of `launchctl`, and run it. `open`,
  `osascript`, `launchctl`, `automator`, `shortcuts`, `defaults`, `crontab`, `at`, `installer`,
  `security`, `sudo`, `login`, `ssh`, `sftp` and `scp` cannot be started at all.
- **No launchd jobs and no LaunchServices:** the `job-creation` and `lsopen` operations are denied,
  so a program cannot submit a launchd job or have LaunchServices open a file or app (both would
  run outside the sandbox). The login-item and background-task services cannot be reached. No Apple
  Events to other apps, no synthetic keyboard or mouse events (`hid-control`), no screen-capture
  services.
- **Preferences:** writing any preferences is denied, and reading them is limited to global
  settings (keyboard, appearance, accessibility, graphics) — not other apps' settings, recent
  documents or accounts.
- **Unix sockets:** a program can connect only to its own bottle's `wineserver`, the system log and
  (with the network on) the DNS resolver. ssh-agent, Docker, tmux, gpg-agent, password-manager
  agents and other bottles' `wineserver`s are unreachable.
- **Clipboard (optional):** with clipboard access turned off, the pasteboard service is blocked, so
  a program cannot read what you copy in other apps. It is **on** by default so copy and paste works.
- **Network off (optional):** with network access turned off, IP connections in and out, the DNS
  resolver socket, network names under `/net` and the background-download service are blocked.
  Network access is **on** by default, because most programs need it.

If `/usr/bin/sandbox-exec` is not available, a sandboxed bottle runs sealed only, and
`decanter bottles verify` reports it.

## Residual risks (read this)

- **`sandbox-exec` is deprecated** by Apple as a public tool, but it is the same Seatbelt
  mechanism that Apple's own system services and tools use, and it still works on current macOS.
  If Apple removes it, sandboxed bottles fall back to sealed, and Decanter tells you.
- The profile **starts from "allow everything"** and then takes away what matters. Wine needs many
  Mach services, IOKit for graphics and so on, so a deny-by-default profile is not practical.
  **Anything the profile does not deny is allowed.** In particular:
  - a program can still **talk to most system (Mach/XPC) services directly**. The ones that start
    programs (launchd, LaunchServices) are expected to refuse a sandboxed caller because of the
    `job-creation` / `lsopen` denials, but other services act for the caller without checking, and
    some of them use the network or the disk on its behalf;
  - it can **see the names, sizes and dates of files** anywhere (only contents and extended
    attributes are protected), and read everything outside your home folder that your account can
    read (system files, `/Applications`, other users' shared files);
  - it can **send signals to and inspect your other processes** (including their command-line
    arguments); Wine needs signals between its own processes, so these are not restricted;
  - it **inherits the privacy permissions of the app that started it**: Decanter, or Terminal when
    you use the CLI. If you gave Terminal Screen Recording or Accessibility access, a program run
    from that Terminal may be able to use them (synthetic input events are denied; screen capture
    through the window server is not);
  - it can write to the shared temporary folders (`/private/tmp`, `/private/var/folders`), where
    other apps also keep files.
- **Network is on by default**. A program can send anything it can read (the bottle's own files,
  shared folders, the clipboard unless you turn it off) to the internet, and can download more code
  into the bottle. Turn network off for programs that do not need it. Even with the network off,
  system services that resolve names or transfer data for other processes may still leak small
  amounts of data.
- A program can do anything it likes **inside its own bottle**. Do not put anything you care about
  in a bottle that runs untrusted software; use one bottle per program.
- **Sealed** bottles have no OS sandbox: malware written to attack Wine can make system calls
  directly and reach your files. **Open** bottles have no protection at all.
- Programs that are already running keep the isolation they were started with. Decanter stops a
  bottle's programs when you change its isolation in the app; in the CLI, run
  `decanter kill <bottle>`.
- **Mac shortcuts** start Wine the way it was started when the shortcut was made: a shortcut made
  while the bottle was sealed or open is not sandboxed. Decanter deletes a bottle's shortcuts in
  `~/Applications/Decanter` when its isolation changes (shortcuts made with `--dir` elsewhere are not
  found; delete them yourself). Starting a shortcut does not re-seal the prefix; the next launch
  from Decanter does. Shortcuts made before this version, and anything you start with Wine outside
  Decanter, are not sandboxed.
- Bugs in macOS, Wine or Decanter can break any of this.

**To analyse known malware, use a disposable virtual machine, not Decanter.**

## Verifying a bottle

```bash
decanter bottles verify <bottle>
```

prints the isolation level, network and clipboard settings, whether `sandbox-exec` is available,
every problem found in the prefix (`drive_c`, `drive_c/users` or `dosdevices` that are not real
folders, drives or folder links that lead outside the bottle), whether the saved sandbox profile
matches the one Decanter would write now, and how many Mac shortcuts the bottle has. It exits with
status 1 when anything is wrong. It does not look for links elsewhere in the prefix (Decanter's
own code does not follow them). `decanter bottles info <bottle>` shows the same next to the
bottle's settings. In the app, use **Check Isolation** in the bottle's Settings.

To see it at work, open a sandboxed bottle's command prompt (`decanter tool <bottle> cmd`): `dir Z:\`
fails because there is no drive Z:, and `dir "%USERPROFILE%\Desktop"` is an empty folder inside the
bottle, not your Mac's Desktop. The generated sandbox profile is plain text in
`~/Library/Application Support/Decanter/Sandbox/`; you can test it yourself:

```bash
sandbox-exec -f <profile> /bin/cat ~/.zshrc                       # refused
sandbox-exec -f <profile> /bin/sh -c 'cp /bin/launchctl /tmp/l && /tmp/l version'   # refused
sandbox-exec -f <profile> /usr/bin/nc -U "$SSH_AUTH_SOCK"         # refused
```

The test suite runs these and more against the real `sandbox-exec` on macOS (see
`SandboxEnforcementTests`).

## Downloads

- **No telemetry and no background network access.** Decanter connects to the network only when
  you ask it to: listing or installing a Wine runtime, installing Winetricks, or running a recipe.
- **HTTPS only.** Decanter refuses URLs that are not `https`, and redirects to anything that is
  not `https`. Recipes whose installer URL is not `https` are dropped.
- **Verified Wine runtimes.** Runtimes are checked against the SHA-256 digest that GitHub publishes
  for each release asset. A runtime whose checksum does not match is deleted and not installed.
  A build with no published checksum is not installed at all (the CLI can override this with
  `--allow-unverified`; the app never installs unverified builds).
- **Pinned Winetricks.** When Winetricks is not installed with Homebrew, Decanter downloads a
  pinned release (20260125) and checks its SHA-256 before using it. Winetricks then downloads
  Microsoft redistributables over HTTPS and checks their hashes itself. It runs inside the
  bottle's sandbox like any other Wine process.
- **Safe extraction.** Archives are listed before extraction. Any entry with an absolute path or a
  `..` component is rejected, and after extraction any symbolic link that leads outside the
  extracted folder makes Decanter delete the whole thing. Ownership is not restored from archives.
- **No shell injection.** Programs are started with `Process` and an argument list, never through a
  shell string. Generated Mac shortcuts quote every value.
- **Gatekeeper stays on for Decanter itself.** The installer does not remove the quarantine flag
  from Decanter.app. The flag is removed only from the Wine runtime Decanter downloads and
  verifies, because unsigned Wine binaries cannot start otherwise.

## How the isolation is tested

- **On every push (CI on macOS):** the `SandboxEnforcementTests` run the real `/usr/bin/sandbox-exec`
  with a profile generated by Decanter and check that a sandboxed process cannot write into or read
  from the home folder (including upper-case and `/System/Volumes/Data` spellings of the path),
  cannot write to the bottle's own settings, cannot hard-link a home-folder file, cannot run
  `osascript`, `open` or a copied `launchctl`, cannot run programs from the prefix or temporary
  folders, cannot connect to other Unix sockets, and has no network when network access is off.
- **With real Wine:** `scripts/verify-isolation.sh` installs a verified Wine build into a throwaway
  folder, runs `cmd.exe` in a sandboxed bottle, and has it try to write into your home folder,
  read a file from it and install a LaunchAgent, with a control step that proves the same commands
  work inside the bottle. Run it on your own Mac:

  ```bash
  ./scripts/verify-isolation.sh
  ```

  This check cannot run on GitHub's hosted macOS runners, because Wine itself does not finish
  starting up there (with or without Decanter). It needs a Mac with a logged-in desktop session.

## Verifying a release

Each GitHub Release includes `SHA256SUMS.txt` and a signed build provenance attestation, which proves
that the files were built by this repository's GitHub Actions workflow from a specific commit:

```bash
shasum -a 256 -c SHA256SUMS.txt
```

```bash
gh attestation verify Decanter-0.1.0.pkg --repo mixutin/decanter
```

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting ("Report a vulnerability" under the
repository's Security tab) instead of a public issue. Ways out of a sandboxed bottle are in
scope.
