#!/bin/bash
# Construit « Pont_Time_Capsule.app » (Apple Silicon + Intel), le .dmg à glisser dans Applications
# et le zip qui le contient (installers/Pont_Time_Capsule_macOS.zip, lien direct du README).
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
NAME="Pont_Time_Capsule"          # nom de fichier : pas d'espaces (GitHub les change en points)
DISPLAY_NAME="Pont Time Capsule"  # nom affiché dans le menu et les notifications
REPO="$(cd "$DIR/.." && pwd)"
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
    <key>CFBundleName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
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

# L'installateur du Pi voyage dans l'app : menu « Installer sur un Raspberry Pi… »
PI="$APP/Contents/Resources/PiInstaller"
mkdir -p "$PI/payload"
(cd "$REPO" && COPYFILE_DISABLE=1 tar --exclude='.DS_Store' -cf - install.sh scripts configs web tools/build-afpfs-ng.sh) | tar -xf - -C "$PI/payload"
install -m 755 "$REPO/installers/macos/Installer-macOS.command" "$PI/Installer-macOS.command"

codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
# .dmg : l'app + un raccourci vers Applications, puis un zip qui le contient
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT/$NAME.dmg" "$OUT/${NAME}_macOS.zip"
hdiutil create -quiet -volname "$DISPLAY_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT/$NAME.dmg"
(cd "$OUT" && zip -X -q "${NAME}_macOS.zip" "$NAME.dmg")
echo "APP_READY $APP"
echo "DMG_READY $OUT/$NAME.dmg"
echo "ZIP_READY $OUT/${NAME}_macOS.zip"
