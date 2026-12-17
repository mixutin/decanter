#!/usr/bin/env bash
# Builds Decanter.app and packages it as a .zip, a drag-to-install .dmg and a .pkg installer.
#
#   VERSION=0.2.0 ./scripts/package.sh        # outputs go to build/dist/
#
# Optional code signing / notarization (all three must be set to notarize):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"
#   INSTALLER_IDENTITY="Developer ID Installer: Name (TEAMID)"
#   NOTARY_PROFILE=<keychain profile created with `xcrun notarytool store-credentials`>
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
VERSION="${VERSION#v}"
APP="build/Decanter.app"
DIST="build/dist"

./scripts/build-app.sh

# Stamp the version into the bundle.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $VERSION" "$APP/Contents/Info.plist"
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-1}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $BUILD_NUMBER" "$APP/Contents/Info.plist"

# Sign (ad-hoc unless a real identity is given). Re-sign after changing Info.plist.
# The CLI in Contents/Helpers is nested code: sign it on its own first, then the app.
CLI="$APP/Contents/Helpers/decanter"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp -s "$SIGN_IDENTITY" "$CLI"
  codesign --force --options runtime --timestamp -s "$SIGN_IDENTITY" "$APP"
else
  codesign --force -s - "$CLI"
  codesign --force -s - "$APP"
fi
codesign --verify --deep --strict "$APP"
lipo -info "$APP/Contents/MacOS/Decanter"

rm -rf "$DIST" && mkdir -p "$DIST"

# 1. Zip
ditto -c -k --keepParent "$APP" "$DIST/Decanter-$VERSION.zip"

# 2. DMG with an Applications shortcut
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Decanter $VERSION" -srcfolder "$STAGE" -ov -format UDZO \
  "$DIST/Decanter-$VERSION.dmg"
rm -rf "$STAGE"

# 3. PKG installer: app into /Applications, CLI linked into /usr/local/bin by postinstall.
PKGROOT="$(mktemp -d)"
mkdir -p "$PKGROOT/Applications"
cp -R "$APP" "$PKGROOT/Applications/"
pkgbuild --root "$PKGROOT" \
  --identifier org.decanter.Decanter \
  --version "$VERSION" \
  --install-location / \
  --scripts scripts/pkg \
  build/Decanter-component.pkg
rm -rf "$PKGROOT"

sed "s/__VERSION__/$VERSION/g" scripts/pkg/distribution.xml > build/distribution.xml
PRODUCT_ARGS=(--distribution build/distribution.xml --package-path build)
if [[ -n "${INSTALLER_IDENTITY:-}" ]]; then
  PRODUCT_ARGS+=(--sign "$INSTALLER_IDENTITY")
fi
productbuild "${PRODUCT_ARGS[@]}" "$DIST/Decanter-$VERSION.pkg"
rm -f build/Decanter-component.pkg build/distribution.xml

# Optional notarization
if [[ -n "${NOTARY_PROFILE:-}" && -n "${SIGN_IDENTITY:-}" && -n "${INSTALLER_IDENTITY:-}" ]]; then
  for f in "$DIST/Decanter-$VERSION.dmg" "$DIST/Decanter-$VERSION.pkg"; do
    xcrun notarytool submit "$f" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$f"
  done
fi

(cd "$DIST" && shasum -a 256 * > SHA256SUMS.txt)
echo "Packages in $DIST:"
ls -lh "$DIST"
