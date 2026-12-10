#!/bin/zsh
# TonieTausch (Swift) bauen (Apple Silicon) und nach ~/Applications installieren
PROJ="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/TonieTausch.app"
mkdir -p "$HOME/Applications"

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "❌ Swift fehlt. Bitte zuerst ausführen:  xcode-select --install  – danach diesen Block erneut einfügen."
else
  echo "==> Baue TonieTausch (Release) …"
  swift build -c release --package-path "$PROJ" > "$PROJ/build.log" 2>&1
  RC=$?
  tail -n 40 "$PROJ/build.log"
  if [ $RC -eq 0 ]; then
    BIN="$(swift build -c release --package-path "$PROJ" --show-bin-path)/TonieTausch"
    pkill -x TonieTausch 2>/dev/null
    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$BIN" "$APP/Contents/MacOS/TonieTausch"
    cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>TonieTausch</string>
  <key>CFBundleDisplayName</key><string>TonieTausch</string>
  <key>CFBundleIdentifier</key><string>local.tonietausch.swift</string>
  <key>CFBundleExecutable</key><string>TonieTausch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>2.0</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDocumentsFolderUsageDescription</key><string>TonieTausch speichert Sicherungen und eigene Titel in Dokumente/TonieTausch-Daten.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>TonieTausch liest und beschreibt die SD-Karte der Toniebox.</string>
</dict></plist>
EOF
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    "$APP/Contents/MacOS/TonieTausch" --make-iconset "$ICONSET"
    iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null
    codesign --force --deep --sign - "$APP" >/dev/null 2>&1
    touch "$APP"
    echo ""
    echo "✅ Fertig: $APP"
  else
    echo "❌ Build fehlgeschlagen – bitte die Ausgabe oben schicken."
  fi
fi
echo "--- Kontrolle ---"
ls -la "$APP/Contents/MacOS" "$APP/Contents/Resources" 2>/dev/null
echo "Quellcode: $PROJ"
