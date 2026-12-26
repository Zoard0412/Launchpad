#!/bin/zsh
# A Launchpad.app elkészítése. Használat:
#   ./build.sh            → build/Launchpad.app
#   ./build.sh install    → elkészíti, az /Applications mappába másolja, és elindítja a háttérben
#   ./build.sh dmg        → dist/Launchpad-<verzió>.dmg, Apple-chipes és inteles Macekre is
# Ellenőrzés: <bin> --selftest [rész] | --render-preview <mappa> | --scan | --help
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Launchpad.app"
ARCHS=(arm64)
[[ "${1:-}" == "dmg" ]] && ARCHS=(arm64 x86_64)
[[ "${1:-}" == "install" ]] && ARCHS=("$(uname -m)")
mkdir -p build
: > build/build.log
BINS=()
for ARCH in $ARCHS; do
    echo "▸ Fordítás ($ARCH)…"
    if ! swift build -c release --arch "$ARCH" --scratch-path ".build/$ARCH" >> build/build.log 2>&1; then
        grep -E "error:" build/build.log || tail -20 build/build.log
        echo "✗ Fordítási hiba – a korábbi változat érintetlen maradt."
        exit 1
    fi
    BIN="$(swift build -c release --arch "$ARCH" --scratch-path ".build/$ARCH" --show-bin-path)/Launchpad"
    [[ -x "$BIN" ]] || { echo "✗ Fordítási hiba"; exit 1; }
    BINS+=("$BIN")
done
grep -E "warning:" build/build.log || true

echo "▸ App csomag összeállítása…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create $BINS -output "$APP/Contents/MacOS/Launchpad"
strip -x "$APP/Contents/MacOS/Launchpad" 2>/dev/null || true
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
plutil -lint -s "$APP"/Contents/Resources/*.lproj/*.strings
if [[ ! -f build/AppIcon.icns || scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
    swift scripts/make-icon.swift build/AppIcon.iconset >/dev/null
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
    rm -rf build/AppIcon.iconset
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --options runtime "$APP" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --strict "$APP" || { echo "Aláírási hiba"; exit 1; }
echo "✓ Kész: $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/Launchpad.app"
    # Csak a saját, telepített példányt állítjuk le, udvariasan.
    if pgrep -f "^$DEST/Contents/MacOS/Launchpad" >/dev/null 2>&1; then
        "$APP/Contents/MacOS/Launchpad" --quit
        for _ in {1..30}; do pgrep -f "^$DEST/Contents/MacOS/Launchpad" >/dev/null 2>&1 || break; sleep 0.1; done
    fi
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open -g "$DEST" --args --background
    echo "✓ Telepítve és a háttérben elindítva: $DEST"
fi

if [[ "${1:-}" == "dmg" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
    DMG="dist/Launchpad-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    mkdir -p dist
    cp -R "$APP" "$STAGE/"
    cp "Resources/Első indítás.txt" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "Launchpad $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov -quiet "$DMG"
    rm -rf "${STAGE:?}"
    echo "✓ Letölthető csomag: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
fi
