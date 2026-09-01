#!/bin/bash
# Creates a local release DMG. Publishing and update feeds stay deliberately
# unconfigured until Lunette has an owned repository, signing key, and release URL.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: release.sh <version>}"
BUILDNUM=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist) + 1 ))

/usr/libexec/PlistBuddy \
  -c "Set :CFBundleShortVersionString $VERSION" \
  -c "Set :CFBundleVersion $BUILDNUM" \
  Resources/Info.plist

./scripts/package-dmg.sh
echo "Built dist/Lunette-$VERSION.dmg. Nothing was uploaded."
