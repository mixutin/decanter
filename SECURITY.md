# Security

Decanter runs Windows programs, so it is built to keep untrusted software from getting further than
the bottle you put it in, and to make sure that what you download from this project is what was built here.

## What Decanter does to stay safe

- **No telemetry and no background network access.** Decanter connects to the network only when
  you ask it to: listing or installing a Wine runtime, installing Winetricks, or running a recipe.
- **HTTPS only.** Downloads over plain HTTP are refused.
- **Verified downloads.** Wine runtimes are checked against the SHA-256 digest that GitHub publishes
  for each release asset. A runtime whose checksum does not match is deleted and not installed.
  A build with no published checksum is not installed at all (the CLI can override this with
  `--allow-unverified`; the app never installs unverified builds).
- **Safe extraction.** Archives are listed before extraction. Any entry with an absolute path or
  `..` is rejected, so an archive cannot write outside its own folder.
- **No shell injection.** Programs are started with `Process` and an argument list, never through a
  shell string. Generated Mac shortcuts quote every value.
- **Gatekeeper stays on for Decanter itself.** The installer does not remove the quarantine flag from
  Decanter.app. The flag is removed only from the Wine runtime Decanter downloads and verifies,
  because unsigned Wine binaries cannot start otherwise.
- **Bottles are not sandboxes.** A Windows program in a bottle can read the files your user account
  can read (Wine maps `Z:` to `/`). Run only software you trust, the same as on Windows. To limit
  this, remove the `Z:` drive in `winecfg` → Drives.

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
repository's Security tab) instead of a public issue.
