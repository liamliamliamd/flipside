#!/bin/zsh
# Builds "Flipside.app", installs it in /Applications and opens it. To just use Flipside, run install.sh instead.
set -e; cd "${0:A:h}"
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT   # outside Documents, whose file metadata breaks signing
A="$B/Flipside.app"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$B/i.iconset"

# Runs a step with a spinner and the time it takes. Shows its output only if it fails.
step() {
  local text=$1 t=$SECONDS i=0 pid; shift
  "$@" >"$B/log" 2>&1 & pid=$!
  if [ -t 1 ]; then
    while kill -0 $pid 2>/dev/null; do printf '\r\033[K  \033[38;5;75m%s\033[0m %s \033[2m%ds\033[0m' "${${(s::):-⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏}[i % 10 + 1]}" "$text" $((SECONDS - t)); i=$((i + 1)); sleep 0.08; done
    printf '\r\033[K'
  fi
  if wait $pid; then printf '  \033[38;5;114m✓\033[0m %s \033[2m%ds\033[0m\n' "$text" $((SECONDS - t))
  else printf '  \033[38;5;203m✗\033[0m %s\n\n' "$text"; cat "$B/log"; exit 1; fi
}
both() { local a b; "$1" $2 & a=$!; "$1" $3 & b=$!; wait $a && wait $b; }
app() { swiftc -O -swift-version 5 -module-name Flipside -target $1-apple-macos13 Sources/*.swift -o "$B/$1"; }
page() { cd remote && CGO_ENABLED=0 GOOS=darwin GOARCH=$1 go build -trimpath -ldflags "-s -w" -o "$B/remote-$1" .; }

command -v swiftc >/dev/null || { echo "  Flipside needs Xcode's command line tools. Install them with: xcode-select --install"; exit 1; }
echo
step "Building the app" both app arm64 x86_64
if command -v go >/dev/null; then step "Building the web page (the first time takes a few minutes)" both page arm64 amd64
else echo "  - Skipping the web page, because Go isn't installed"; fi

pack() {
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
<key>CFBundleShortVersionString</key><string>1.1.2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSMultipleInstancesProhibited</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
xattr -cr "$A"; codesign --force -s - "$A"
}
install() {
  pkill -x Flipside || true; for i in {1..20}; do pgrep -x Flipside >/dev/null || break; sleep 0.5; done
  rm -rf "/Applications/Flipside.app"; ditto "$A" "/Applications/Flipside.app"
}
step "Packing it up" pack
step "Installing in Applications" install
[ -n "$CI" ] || { open /Applications/Flipside.app; printf '\n  Flipside is open. Look for the little switch in your menu bar.\n'; }
echo
