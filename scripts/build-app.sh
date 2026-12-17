#!/usr/bin/env bash
# Builds build/Decanter.app from the SwiftPM products (macOS only).
#
#   ./scripts/build-app.sh                 # release build, version 0.1.0
#   CONFIG=debug VERSION=0.2.0 ./scripts/build-app.sh
#
# Layout:
#   Decanter.app/Contents/Info.plist                         (from Resources/Info.plist)
#   Decanter.app/Contents/MacOS/Decanter                     (the DecanterApp executable)
#   Decanter.app/Contents/Helpers/decanter                   (the command-line tool)
# Recipes are compiled into the binaries, so there is no resource bundle to copy.
# The CLI and the app are ad-hoc signed (the CLI first, as nested code).
# scripts/package.sh re-signs with a real identity when given one.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: Decanter.app can only be built on macOS." >&2
  exit 1
fi

CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-0.1.0}"
VERSION="${VERSION#v}"
BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
APP="$ROOT/build/Decanter.app"
PLIST_TEMPLATE="$ROOT/Resources/Info.plist"

case "$CONFIG" in
  release|debug) ;;
  *) echo "error: CONFIG must be 'release' or 'debug' (got '$CONFIG')." >&2; exit 1 ;;
esac
if [[ ! "$VERSION" =~ ^[0-9A-Za-z.+-]+$ ]]; then
  echo "error: VERSION contains unexpected characters: '$VERSION'" >&2
  exit 1
fi
if [[ ! "$BUILD_NUMBER" =~ ^[0-9.]+$ ]]; then
  BUILD_NUMBER=1
fi

# Universal (Apple Silicon + Intel) by default. Set ARCHS="arm64" for a faster single-arch build.
ARCHS="${ARCHS:-arm64 x86_64}"
ARCH_FLAGS=()
for a in $ARCHS; do ARCH_FLAGS+=(--arch "$a"); done

echo "==> Building DecanterApp and decanter ($CONFIG, $ARCHS)"
swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" --product DecanterApp
swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" --product decanter
BIN_PATH="$(swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" --show-bin-path)"

for f in "$BIN_PATH/DecanterApp" "$BIN_PATH/decanter"; do
  if [[ ! -x "$f" ]]; then
    echo "error: expected build product not found: $f" >&2
    exit 1
  fi
done

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

cp "$BIN_PATH/DecanterApp" "$APP/Contents/MacOS/Decanter"
# Contents/Helpers is a standard location for nested code, so it is signed as code, not
# sealed as a plain resource.
cp "$BIN_PATH/decanter" "$APP/Contents/Helpers/decanter"
chmod 755 "$APP/Contents/MacOS/Decanter" "$APP/Contents/Helpers/decanter"

sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD_NUMBER/g" \
  "$PLIST_TEMPLATE" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Strip extended attributes (e.g. quarantine, Finder info) that would break signing.
xattr -cr "$APP" 2>/dev/null || true

echo "==> Signing (ad-hoc)"
# Nested code first, then the app that seals it.
codesign --force -s - "$APP/Contents/Helpers/decanter"
codesign --force -s - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP (version $VERSION, build $BUILD_NUMBER)"
