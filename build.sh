#!/bin/zsh
# A Converter.app összeállítása. Használat:
#   ./build.sh            → fordítás a ./build/Converter.app mappába
#   ./build.sh install    → fordítás, másolás az /Applications mappába és indítás (futó appot nem állít le)
#   ./build.sh dmg        → letölthető csomag: dist/Converter-<verzió>.dmg
# Diagnosztika (a bináris közvetlen futtatásával):
#   <bin> --probe <fájl>…                 forrásfájl elemzése
#   <bin> --formats                       elérhető formátumok és kodekek
#   <bin> --convert <fájl> --to <formátum> [--out <mappa>] [k=v …]   átalakítás parancssorból
#                                         (--out nélkül a forrás mellé ment!)
#   <bin> --check-l10n                    a fordítási tábla ellenőrzése (bármelyikhez: --lang <kód>)
#   <bin> --selftest <mappa> [--only video|audio|image|params|flow]
#   <bin> --bench <mappa> [--to fmt] [--no-run] <fájlok…>            teljesítménymérés
#   <bin> --render-preview <mappa> [fájlok…] [--select N] [--to fmt] [--set k=v] [--run] [--out mappa] [--dark]
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Converter.app"
echo "▸ Fordítás (release)…"
LOG="$(mktemp)"
swift build -c release --arch arm64 >"$LOG" 2>&1 || { grep -E "error" "$LOG" || cat "$LOG"; rm -f "$LOG"; echo "✗ Fordítási hiba"; exit 1; }
rm -f "$LOG"
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Converter"
[[ -x "$BIN" ]] || { echo "Fordítási hiba"; exit 1; }

echo "▸ Segédprogramok (ffmpeg, ffprobe, cwebp) becsomagolása…"
TOOLS_OK=1
python3 scripts/bundle-tools.py build/tools || TOOLS_OK=0

echo "▸ App csomag összeállítása…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Converter"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/Licenses"
cp LICENSE "$APP/Contents/Resources/Licenses/Converter-LICENSE.txt"
if [[ $TOOLS_OK == 1 ]]; then
    cp -R build/tools/Helpers "$APP/Contents/Helpers"
    cp -R build/tools/Frameworks "$APP/Contents/Frameworks"
    cp -R build/tools/Licenses/ "$APP/Contents/Resources/Licenses"
    # A Homebrew a build gépének macOS-ére fordít: a legkisebb támogatott rendszert a becsomagolt programok szabják meg.
    MIN="$(for f in "$APP"/Contents/Helpers/* "$APP"/Contents/Frameworks/*; do
        otool -l "$f" | awk '/LC_BUILD_VERSION/{b=1} b && $1=="minos"{print $2; exit}'
    done | cut -d. -f1 | sort -n | tail -1)"
    [[ -n "$MIN" ]] && plutil -replace LSMinimumSystemVersion -string "$MIN.0" "$APP/Contents/Info.plist"
else
    echo "  figyelem: beépített ffmpeg nélkül készül az app – a gépre telepített ffmpeg-et fogja használni"
fi

if [[ ! -f build/AppIcon.icns || scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
    swift scripts/make-icon.swift build/AppIcon.iconset >/dev/null
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
    rm -rf build/AppIcon.iconset
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --deep --strict "$APP" || { echo "Aláírási hiba"; exit 1; }
echo "✓ Kész: $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/Converter.app"
    # Futó appot nem állítunk le: lehet, hogy épp átalakít.
    if pgrep -x Converter >/dev/null; then
        echo "✗ A Converter most fut – lépj ki belőle, aztán indítsd újra a telepítést."; exit 1
    fi
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "✓ Telepítve és elindítva: $DEST"
fi

if [[ "${1:-}" == "dmg" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
    DMG="dist/Converter-$VERSION.dmg"
    STAGE="$(mktemp -d)"
    mkdir -p dist
    cp -R "$APP" "$STAGE/"
    cp "Resources/Első indítás.txt" "$STAGE/"
    cp build/tools/Licenses/THIRD-PARTY.md dist/THIRD-PARTY.md
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "Converter $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov -quiet "$DMG"
    rm -rf "${STAGE:?}"
    echo "✓ Letölthető csomag: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
fi
