#!/bin/bash
# SIGN_IDENTITY can name a Developer ID Application certificate. Local builds use ad hoc signing.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && ${1:-} != --app-only ) ]]; then
    echo "Usage: packaging/build.sh [--app-only]" >&2
    exit 64
fi

scripts/bootstrap.sh
scripts/build-editor.sh
swift build -c release
version=$(.build/release/Seacadence --version)

mkdir -p dist
work=$(mktemp -d dist/.packaging.XXXXXXXX)
trap 'rm -r "$work"' EXIT
stage="$work/image"
app="$stage/Seacadence.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$resources/Models"
helper="$app/Contents/Helpers/SeacadenceEditor"
cp .local/smart/build/SeacadenceEditor "$helper"
strip -x "$helper"
cp .build/release/Seacadence "$app/Contents/MacOS/Seacadence"
strip -x "$app/Contents/MacOS/Seacadence"
swift packaging/icon.swift "$work/Seacadence.icns"
cp "$work/Seacadence.icns" "$resources/"
cp .local/models/{en-ru-uk.tzf,silero_vad.onnx,tinypar.tpar,tinylid.bin} "$resources/Models/"
ditto packaging/Licenses "$resources/Licenses"
cp LICENSE "$resources/Licenses/Seacadence.txt"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.hteppl.Seacadence</string>
  <key>CFBundleName</key><string>Seacadence</string>
  <key>CFBundleDisplayName</key><string>Seacadence</string>
  <key>CFBundleExecutable</key><string>Seacadence</string>
  <key>CFBundleIconFile</key><string>Seacadence.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Seacadence uses the microphone during dictation and voice edits. Speech is transcribed on this Mac.</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    cat > "$work/Entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
PLIST
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$helper"
    codesign --force --options runtime --timestamp --entitlements "$work/Entitlements.plist" \
        --sign "$SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$helper"
    codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
# Check the assembled executables before replacing any existing build.
for binary in "$app/Contents/MacOS/Seacadence" "$helper"; do
    test -x "$binary"
    test "$(lipo -archs "$binary")" = "$(uname -m)"
    if otool -L "$binary" | grep -E '^[[:space:]]+(/Users/|/opt/|/usr/local/|/private/|/Volumes/)'; then
        echo "Unexpected dependency outside macOS in $binary" >&2
        exit 1
    fi
done
test "$("$app/Contents/MacOS/Seacadence" --version)" = "$version"

if [[ ${1:-} != --app-only ]]; then
    ln -s /Applications "$stage/Applications"
    dmg="Seacadence-$version-$(uname -m).dmg"
    hdiutil create -quiet -volname Seacadence -srcfolder "$stage" -format ULFO "$work/$dmg"
    hdiutil verify -quiet "$work/$dmg"
    mv -f "$work/$dmg" "dist/$dmg"
    echo "dist/$dmg"
fi
if [[ -e dist/Seacadence.app || -L dist/Seacadence.app ]]; then
    mv dist/Seacadence.app "$work/previous.app"
fi
mv "$app" dist/Seacadence.app
echo "dist/Seacadence.app"
