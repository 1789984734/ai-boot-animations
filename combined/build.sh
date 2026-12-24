#!/bin/zsh
# 构建一个包含 Codex 和 Antigravity 动画的 macOS 通用应用。
set -euo pipefail
cd "${0:A:h}"

mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
name=CodexAntigravityBootAnimation
app="$stage/$name.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"

for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos13" -o "$stage/$arch" \
    Sources/*.swift ../macos/{AnimationPlayback,LocalMP4}.swift ../workshop/SteamWorkshop{,Sheet}.swift \
    -framework AppKit -framework AVFoundation -framework AVKit -framework Security
done
lipo -create "$stage/arm64" "$stage/x86_64" -output "$app/Contents/MacOS/$name"

cp ../LICENSE "$resources/"
tar --format ustar --uid 0 --gid 0 --uname root --gname root --no-mac-metadata \
  -czf "$resources/$name-source.tar.gz" -C .. \
  LICENSE combined/Sources combined/build.sh combined/README.txt macos/AnimationPlayback.swift macos/LocalMP4.swift \
  workshop/SteamWorkshop.swift workshop/SteamWorkshopSheet.swift workshop/build-helper.sh workshop/depot-downloader.patch workshop/WorkshopPolicy.cs

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.wynneceles.codex-antigravity-boot-animation</string>
  <key>CFBundleName</key><string>Codex 与 Antigravity 动画</string>
  <key>CFBundleExecutable</key><string>CodexAntigravityBootAnimation</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.3</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

zsh ../workshop/build-helper.sh "$app/Contents/Helpers" "$resources"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
rm -rf "build/$name.app"
mv "$app" build/
echo "打包完成：build/$name.app"
