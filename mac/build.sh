#!/bin/bash
# Tests and builds the Mac app for Apple and Intel chips. Needs a Mac with Xcode or its command line tools.
set -euo pipefail
cd "$(dirname "$0")"
version=$(cat version.txt)
out=build; app="$out/SLM Optimizations.app"
rm -rf "$out"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
flags=(-swift-version 5 -parse-as-library)

swiftc "${flags[@]}" Core.swift Words.swift Tests.swift -o "$out/tests" & a=$!
swiftc "${flags[@]}" -O -target arm64-apple-macos13.0 Core.swift Words.swift Cat.swift App.swift -o "$out/arm" & b=$!
swiftc "${flags[@]}" -O -target x86_64-apple-macos13.0 Core.swift Words.swift Cat.swift App.swift -o "$out/intel" & c=$!
wait $a; wait $b; wait $c
"$out/tests"

lipo -create "$out/arm" "$out/intel" -output "$app/Contents/MacOS/SLM Optimizations"
mkdir "$out/icon.iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size icon.png --out "$out/icon.iconset/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) icon.png --out "$out/icon.iconset/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$out/icon.iconset" -o "$app/Contents/Resources/icon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SLM Optimizations</string>
<key>CFBundleExecutable</key><string>SLM Optimizations</string>
<key>CFBundleIdentifier</key><string>io.github.slm385.slm-optimizations</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Signed without an Apple account; macOS asks the user to approve the app once.
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir "$out/disk"; cp -R "$app" "$out/disk/"; ln -s /Applications "$out/disk/Applications"
hdiutil create -quiet -volname "SLM Optimizations" -srcfolder "$out/disk" -format UDZO "$out/SLM-Optimizations-Mac.dmg"
printf 'version=%s\nfile=SLM-Optimizations-Mac.dmg\nsha256=%s\n' "$version" "$(shasum -a 256 "$out/SLM-Optimizations-Mac.dmg" | cut -d' ' -f1)" > "$out/mac-update.txt"
cat "$out/mac-update.txt"
