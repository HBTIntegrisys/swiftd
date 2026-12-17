#!/bin/zsh
# Builds "Drive Downloader.app" for Intel and Apple chips and packs it into a .dmg. Needs only Apple's Command Line Tools.
set -euo pipefail
cd "${0:A:h}"
version=$(cat VERSION)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
app="$work/dmg/Drive Downloader.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/AppIcon.iconset" dist
for arch in x86_64 arm64; do
  swiftc -swift-version 5 -O -target $arch-apple-macos13.0 -module-name DriveDownloader Sources/Core/*.swift Sources/App/*.swift -o "$work/$arch"
done
lipo -create "$work/x86_64" "$work/arm64" -output "$app/Contents/MacOS/DriveDownloader"
swiftc Packaging/icon.swift -o "$work/icon" && "$work/icon" "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Packaging/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
ln -s /Applications "$work/dmg/Applications"
cp "Packaging/How to open the first time.txt" "$work/dmg/"
rm -f dist/*
hdiutil create -quiet -volname "Drive Downloader" -srcfolder "$work/dmg" -fs HFS+ -format UDZO "dist/Drive-Downloader-$version.dmg"
(cd dist && shasum -a 256 *.dmg > SHA256SUMS.txt)
echo "Built dist/Drive-Downloader-$version.dmg"
