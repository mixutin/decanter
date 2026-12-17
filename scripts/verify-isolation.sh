#!/usr/bin/env bash
# End-to-end isolation check on a real Mac.
#
# Installs a verified Wine build into a throwaway Decanter home, creates a sandboxed bottle,
# runs Windows code in it, and has that code try to reach the Mac: write into your home
# folder, read a file from it, and install a LaunchAgent. A control step proves the same
# commands work inside the bottle, so a pass means the sandbox blocked them.
#
#   ./scripts/verify-isolation.sh             # uses `decanter` from PATH, else builds it
#   DECANTER=/path/to/decanter ./scripts/verify-isolation.sh
#
# Nothing outside the temporary folder is changed, except a probe file in your home folder
# (removed at the end). Needs a logged-in GUI session: Wine does not start on headless machines.
set -uo pipefail

cd "$(dirname "$0")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/decanter-verify.XXXXXX")"
export DECANTER_HOME="$WORK/home"
PROBE="$HOME/decanter-isolation-probe-$$.txt"
PWNED="$HOME/decanter-isolation-pwned-$$.txt"
AGENT="$HOME/Library/LaunchAgents/org.decanter.isolation-probe-$$.plist"
BOTTLE=Verify

cleanup() {
  "$DECANTER" kill "$BOTTLE" >/dev/null 2>&1 || true
  rm -f "$PROBE" "$PWNED" "$AGENT"
  rm -rf "$WORK"
}
trap cleanup EXIT

if [[ -z "${DECANTER:-}" ]]; then
  if command -v decanter >/dev/null 2>&1; then
    DECANTER="$(command -v decanter)"
  else
    echo "==> Building the decanter CLI"
    swift build -c release --product decanter >/dev/null
    DECANTER="$(swift build -c release --show-bin-path)/decanter"
  fi
fi

# Runs a command with a time limit; on timeout stops this bottle's Wine processes.
limit() {
  local secs=$1; shift
  "$@" & local pid=$!
  ( sleep "$secs"; echo "  (timed out after ${secs}s)"; "$DECANTER" kill "$BOTTLE" >/dev/null 2>&1; kill "$pid" 2>/dev/null ) &
  local watcher=$!
  wait "$pid"; local rc=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
  return $rc
}
# Mac path as a Windows \\?\unix path with backslashes (cmd treats "/" as a switch).
unixpath() { local p="${1//\//\\}"; printf '\\\\?\\unix%s' "$p"; }
win() { limit 600 "$DECANTER" run "$BOTTLE" 'C:\windows\system32\cmd.exe' --wait -- /c "$1" >/dev/null 2>&1; }

echo "==> Installing a verified Wine runtime (this downloads about 200 MB)"
RELEASE="$("$DECANTER" runtimes available | grep -oE 'wine-stable-[0-9][0-9._]*' | head -1)"
[[ -n "$RELEASE" ]] || { echo "error: no Wine release found"; exit 2; }
"$DECANTER" runtimes install "$RELEASE" || exit 2

echo "==> Creating a sandboxed bottle"
"$DECANTER" bottles create "$BOTTLE" --no-init >/dev/null || exit 2
"$DECANTER" bottles set "$BOTTLE" dll.mscoree=d dll.mshtml=d >/dev/null || exit 2
PREFIX="$DECANTER_HOME/Bottles/$BOTTLE/prefix"

echo "==> Running Windows code in the bottle (first start sets up Wine, about a minute)"
win 'echo hello-from-windows> C:\users\Public\hello.txt'
if ! grep -q hello-from-windows "$PREFIX/drive_c/users/Public/hello.txt" 2>/dev/null; then
  echo "FAIL: Windows code did not run in the bottle. See $DECANTER_HOME/Logs (kept)."
  trap - EXIT; exit 2
fi
echo "    ok: cmd.exe ran inside the sandbox"

echo "==> Control: the escape commands, aimed inside the bottle, must work"
win "copy C:\\windows\\win.ini \"$(unixpath "$PREFIX/drive_c/users/Public/control.ini")\""
[[ -e "$PREFIX/drive_c/users/Public/control.ini" ]] || { echo "FAIL: control step did not work; results would not be meaningful"; exit 2; }
echo "    ok"

echo "==> Windows code tries to reach your Mac"
echo "decanter isolation probe" > "$PROBE"
fail=0
win "copy C:\\windows\\win.ini \"$(unixpath "$PWNED")\""
if [[ -e "$PWNED" ]]; then echo "FAIL: wrote a file into your home folder"; fail=1; else echo "    blocked: writing into your home folder"; fi
win "copy \"$(unixpath "$PROBE")\" C:\\users\\Public\\stolen.txt"
if grep -q "isolation probe" "$PREFIX/drive_c/users/Public/stolen.txt" 2>/dev/null; then echo "FAIL: read a file from your home folder"; fail=1; else echo "    blocked: reading a file from your home folder"; fi
win "copy C:\\windows\\win.ini \"$(unixpath "$AGENT")\""
if [[ -e "$AGENT" ]]; then echo "FAIL: created a LaunchAgent"; fail=1; else echo "    blocked: installing a LaunchAgent"; fi
if [[ -e "$PREFIX/dosdevices/z:" ]]; then echo "FAIL: drive Z: exists"; fail=1; else echo "    ok: no drive Z:"; fi

"$DECANTER" bottles verify "$BOTTLE" >/dev/null 2>&1 && echo "    ok: decanter bottles verify" || { echo "FAIL: decanter bottles verify reported problems"; fail=1; }

if [[ $fail -eq 0 ]]; then echo "PASS: the bottle could not reach your Mac."; else echo "FAILED: see above."; fi
exit $fail
