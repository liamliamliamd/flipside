#!/bin/zsh
# Builds "Flipside.app" and installs it in /Applications.
set -e; cd "${0:A:h}"
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT   # outside Documents, whose file metadata breaks signing
A="$B/Flipside.app"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$B/i.iconset"
for a in arm64 x86_64; do swiftc -O -swift-version 5 -module-name Flipside -target $a-apple-macos13 Sources/*.swift -o "$B/$a" & done
# The web page helper needs Go. Without it, everything else still works.
if command -v go >/dev/null; then
  for a in arm64 amd64; do (cd remote && CGO_ENABLED=0 GOOS=darwin GOARCH=$a go build -trimpath -ldflags "-s -w" -o "$B/remote-$a" .) & done
fi
wait
lipo -create "$B/arm64" "$B/x86_64" -output "$A/Contents/MacOS/Flipside"
if command -v go >/dev/null; then
  lipo -create "$B/remote-arm64" "$B/remote-amd64" -output "$A/Contents/MacOS/flipside-remote"; codesign --force -s - "$A/Contents/MacOS/flipside-remote"
fi
cp Resources/[fm]?.png Resources/watchdog.sh "$A/Contents/Resources/"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon.png --out "$B/i.iconset/"icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/icon.png --out "$B/i.iconset/"icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns "$B/i.iconset" -o "$A/Contents/Resources/icon.icns"; rm -r "$B/i.iconset"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.flipside</string>
<key>CFBundleName</key><string>Flipside</string>
<key>CFBundleExecutable</key><string>Flipside</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
xattr -cr "$A"; codesign --force -s - "$A"
rm -rf "/Applications/Flipside.app"; ditto "$A" "/Applications/Flipside.app"; echo "installed"
