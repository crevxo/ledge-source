#!/bin/bash
# Builds a universal (arm64 + x86_64) Ledge.app and packages it into a
# drag-to-Applications DMG at dist/Ledge-<version>.dmg for installing on
# other Macs.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist 2>/dev/null || echo "0.1.0")

echo "Building universal binary…"
swift build -c release --arch arm64 --arch x86_64

# Ask SwiftPM where it put the universal build; the folder moved in newer Xcode
# (.build/apple/Products/Release before, .build/out/Products/Release now).
BUILD="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
APP="dist/Ledge.app"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BUILD/Ledge" "$APP/Contents/MacOS/Ledge"
cp Resources/Info.plist "$APP/Contents/"

shopt -s nullglob
for bundle in "$BUILD"/*.bundle; do
  cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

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
  "$APP/Contents/MacOS/Ledge" 2>/dev/null || true

if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
fi

# Ad-hoc signature WITHOUT hardened runtime: --options runtime enables library
# validation, which rejects our bundled dylib on other machines ("different
# Team IDs" dyld abort) because ad-hoc signatures carry no team. Hardened
# runtime is only used in scripts/notarize.sh where a real Developer ID signs
# every Mach-O with the same team.
codesign --force --deep --sign - "$APP"

echo "Archs: $(lipo -archs "$APP/Contents/MacOS/Ledge")"

DMG="dist/Ledge-$VERSION.dmg"
TOOLS=.build/dmgtools
[ -x "$TOOLS/bin/dmgbuild" ] || { python3 -m venv "$TOOLS" && "$TOOLS/bin/pip" install -q dmgbuild; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swift Tools/makedmgbackground.swift "$WORK/bg.png" 1
swift Tools/makedmgbackground.swift "$WORK/bg@2x.png" 2
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/bg.tiff" >/dev/null
cat > "$WORK/settings.py" <<PY
files = ["dist/Ledge.app", "Tools/Opening Help.txt"]
symlinks = {"Applications": "/Applications"}
background = "$WORK/bg.tiff"
window_rect = ((200, 200), (640, 472))
icon_size = 112
text_size = 13
icon_locations = {"Ledge.app": (170, 146), "Applications": (470, 146), "Opening Help.txt": (518, 341)}
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
format = "UDZO"
PY
"$TOOLS/bin/dmgbuild" -s "$WORK/settings.py" "Ledge" "$WORK/Ledge.dmg"
hdiutil verify "$WORK/Ledge.dmg" >/dev/null
mv -f "$WORK/Ledge.dmg" "$DMG"
echo "==> done: $DMG"
