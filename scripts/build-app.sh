#!/bin/bash
# Builds Lunette.app into dist/ from the SPM executable target.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"

BUILD=".build/$CONFIG"
APP="dist/Lunette.app"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BUILD/Lunette" "$APP/Contents/MacOS/Lunette"
cp Resources/Info.plist "$APP/Contents/"

# SPM resource bundles must sit in Contents/Resources for Bundle.module to resolve.
for bundle in "$BUILD"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

# Dynamic-library products (MediaRemoteAdapter) go into Contents/Frameworks.
shopt -s nullglob
for dylib in "$BUILD"/*.dylib; do
  cp "$dylib" "$APP/Contents/Frameworks/"
done
shopt -u nullglob
shopt -s nullglob
for fw in "$BUILD"/*.framework; do
  cp -R "$fw" "$APP/Contents/Frameworks/"
done
shopt -u nullglob
/usr/bin/install_name_tool -add_rpath "@executable_path/../Frameworks" \
  "$APP/Contents/MacOS/Lunette" 2>/dev/null || true

if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
fi

# Ad-hoc signing pins the designated requirement to the cdhash, which changes on
# every rebuild — so macOS treats each build as a brand-new app and drops its
# Accessibility grant (needed for the media-key event tap). Signing with a stable
# self-signed certificate instead makes the requirement
# `identifier com.santiago.lunette and certificate leaf = <cert>`, which survives
# rebuilds. Falls back to ad-hoc so the script still works without the cert.
IDENTITY="${LOCAL_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -o '"[^"]*Local Signing[^"]*"' | head -1 | tr -d '"')
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
  echo "warning: no local signing certificate found; using ad-hoc." >&2
  echo "         Accessibility permission will reset on every rebuild." >&2
fi

# Inner code first, then the bundle. --deep is unreliable for anything but ad-hoc.
shopt -s nullglob
for dylib in "$APP/Contents/Frameworks"/*.dylib; do
  codesign --force --sign "$IDENTITY" "$dylib"
done
shopt -u nullglob
codesign --force --sign "$IDENTITY" --entitlements Resources/Lunette.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (signed: $IDENTITY)"
