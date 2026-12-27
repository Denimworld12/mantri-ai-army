#!/bin/sh
# Builds "MANTRI AI Army.app" from the Swift package.
#
#   Scripts/build-app.sh [debug|release]      (default: release)
#
# The app lands in build/. It is signed ad hoc, which is enough to run it on
# the Mac that built it and for macOS to let it post notifications.
set -eu

configuration="${1:-release}"
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
app="$root/build/MANTRI AI Army.app"

swift build --package-path "$root" -c "$configuration" --product MantriApp
products="$(swift build --package-path "$root" -c "$configuration" --show-bin-path)"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/MantriApp" "$app/Contents/MacOS/MantriApp"
# The court's persona files. CourtDefinition.bundledDirectory looks for them here.
cp -R "$products/MantriAIArmy_MantriCore.bundle" "$app/Contents/Resources/"
# The window's page. PageFiles.directory looks for it here.
cp -R "$products/MantriAIArmy_MantriAppUI.bundle" "$app/Contents/Resources/"
cp "$root/Scripts/Info.plist" "$app/Contents/Info.plist"
# The app icon. Info.plist names it in CFBundleIconFile; Scripts/AppIcon.svg is its source.
cp "$root/Scripts/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$app"
echo "$app"
