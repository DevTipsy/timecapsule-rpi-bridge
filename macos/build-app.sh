#!/bin/bash
# Construit « Pont Time Capsule.app » (Apple Silicon + Intel) et un zip prêt à distribuer.
# Usage : bash macos/build-app.sh [dossier_de_sortie]
#
# Sans compte développeur Apple, l'app est signée « ad hoc » : au premier lancement sur
# un autre Mac, il faut faire clic droit > Ouvrir. Avec un certificat Developer ID,
# définir SIGN_IDENTITY="Developer ID Application: ..." pour une signature normale.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$(cd "$DIR/.." && pwd)/dist"
[ $# -gt 0 ] && OUT="$1"
mkdir -p "$OUT" && OUT="$(cd "$OUT" && pwd)"   # chemin absolu : on change de dossier plus bas
NAME="Pont Time Capsule"
EXE=TimeCapsuleBridge
VERSION="$(git -C "$DIR" describe --tags --always 2>/dev/null | sed 's/^v//' || echo 0.0.0)"
SHORT="$(printf '%s' "$VERSION" | grep -oE '^[0-9]+(\.[0-9]+){0,2}' || echo 0.0.0)"
[ -n "$SHORT" ] || SHORT=0.0.0

cd "$DIR"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$EXE"

APP="$OUT/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXE"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>io.github.devtipsy.timecapsule-bridge</string>
    <key>CFBundleExecutable</key><string>$EXE</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$SHORT</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Pour trouver le Raspberry Pi qui relie votre Time Capsule et afficher son état.</string>
    <key>NSBonjourServices</key>
    <array><string>_tcbridge._tcp</string><string>_http._tcp</string></array>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
(cd "$OUT" && rm -f "$NAME.zip" && ditto -c -k --keepParent "$NAME.app" "$NAME.zip")
echo "APP_READY $APP"
echo "ZIP_READY $OUT/$NAME.zip"
