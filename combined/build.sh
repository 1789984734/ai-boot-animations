#!/bin/zsh
# 构建适用于 Apple 芯片的 Codex 与 Antigravity 二合一应用。
set -euo pipefail
cd "${0:A:h}"

mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
name=CodexAntigravityBootAnimation
arch=arm64
app="$stage/$name.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"

swiftc -O -target "$arch-apple-macos13" -o "$app/Contents/MacOS/$name" \
  Sources/*.swift ../macos/{AnimationPlayback,LocalMP4}.swift ../workshop/SteamWorkshop{,Diagnostics,Sheet}.swift \
  -framework AppKit -framework AVFoundation -framework AVKit -framework Security

cp ../LICENSE "$resources/"
tar --format ustar --uid 0 --gid 0 --uname root --gname root --no-mac-metadata \
  -czf "$resources/$name-source.tar.gz" -C .. \
  LICENSE combined/Sources combined/build.sh combined/README.txt macos/AnimationPlayback.swift macos/LocalMP4.swift \
  workshop/SteamWorkshop{,Diagnostics,Sheet}.swift workshop/build-helper.sh workshop/depot-downloader.patch workshop/Workshop{Policy,Diagnostics}.cs

version="${APP_VERSION:-1.0.4}"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.wynneceles.codex-antigravity-boot-animation</string>
  <key>CFBundleName</key><string>Codex 与 Antigravity 动画</string>
  <key>CFBundleExecutable</key><string>CodexAntigravityBootAnimation</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

zsh ../workshop/build-helper.sh "$app/Contents/Helpers" "$resources" "$arch"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
rm -rf "build/$name.app"
mv "$app" build/
echo "打包完成：build/$name.app"
