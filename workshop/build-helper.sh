#!/bin/zsh
set -euo pipefail

workshop_dir="${0:A:h}"
helper_dest="$1"
resource_dest="$2"
# 旧的独立版默认构建通用包。二合一版显式传入主程序的目标架构。
target="${3:-universal}"
trim_options=()
case "$target" in
  arm64)
    platforms=(arm64)
    # SteamKit2 和 protobuf-net 依赖反射。完全裁剪会破坏登录会话的读写。
    # .NET 10 裁剪默认禁用 DefaultValueAttribute，导致 SteamKit 请求头丢失方法名和任务编号。
    trim_options=(-p:PublishTrimmed=true -p:TrimMode=partial -p:_DefaultValueAttributeSupport=true)
    ;;
  universal) platforms=(arm64 x64) ;;
  *) echo "不支持的下载器目标架构 $target" >&2; exit 1 ;;
esac
cache="$workshop_dir/build"
sdk_version=10.0.404
depot_commit=c553ef4d60c00a4f5fd16c9fe017f569001589ff
depot_sha=169c45f707f9d14c5c080483244ae8841afe79a8bd3bc113dfe63933a1300247

mkdir -p "$cache"
zmodload zsh/system
touch "$cache/build.lock"
zsystem flock -t 240 "$cache/build.lock"

helper_sources=("$workshop_dir"/Workshop{Policy,Diagnostics}.cs)
fingerprint=$(cat "$0" "$workshop_dir/depot-downloader.patch" "${helper_sources[@]}" | shasum -a 256 | cut -d ' ' -f 1)
payload="$cache/$fingerprint-$target"
stage=$(mktemp -d "$cache/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

get_dotnet() {
  local architecture sdk_sha archive sdk_dir
  case "$(uname -m)" in
    arm64)
      architecture=arm64
      sdk_sha=1c9a13f625d0c08f08ef5a53597bababe3d2473527e98db2199210940c69dd5fc599a39a4d7c30ebf297ca2334a81b2f64b9bf05ff99585de9af4a5d85215e96
      ;;
    x86_64)
      architecture=x64
      sdk_sha=88ca5dac50562b619f852b1b9845f85243f00434be52d2149db18ab4dc05f527f3fca8e1dac82e87b9eeb46a98de1ba4a6d612714caf2222f37b95aeebb611b6
      ;;
    *) echo "不支持当前 Mac 架构" >&2; return 1 ;;
  esac
  sdk_dir="$cache/dotnet-$sdk_version-$architecture"
  if [[ ! -x "$sdk_dir/dotnet" ]]; then
    echo "正在下载用于构建 Steam 下载器的 .NET SDK…" >&2
    archive="$stage/sdk.tar.gz"
    curl -fLsS --retry 2 "https://builds.dotnet.microsoft.com/dotnet/Sdk/$sdk_version/dotnet-sdk-$sdk_version-osx-$architecture.tar.gz" -o "$archive"
    print -r -- "$sdk_sha  $archive" | shasum -a 512 -c >&2
    mkdir "$stage/sdk"
    tar -xzf "$archive" -C "$stage/sdk"
    mv "$stage/sdk" "$sdk_dir"
  fi
  print -r -- "$sdk_dir/dotnet"
}

build_payload() {
  local dotnet_bin source_dir archive platform
  dotnet_bin=$(get_dotnet)
  source_dir="$stage/DepotDownloader"
  archive="$stage/source.tar.gz"
  mkdir "$source_dir" "$stage/payload"
  curl -fLsS --retry 2 "https://codeload.github.com/SteamRE/DepotDownloader/tar.gz/$depot_commit" -o "$archive"
  print -r -- "$depot_sha  $archive" | shasum -a 256 -c
  tar -xzf "$archive" -C "$source_dir" --strip-components 1
  (cd "$source_dir" && patch -s -p1 < "$workshop_dir/depot-downloader.patch")
  cp "${helper_sources[@]}" "$source_dir/DepotDownloader/"
  tar --format ustar --uid 0 --gid 0 --uname root --gname root --no-mac-metadata \
    -czf "$stage/payload/DepotDownloader-source.tar.gz" -C "$stage" DepotDownloader
  cp "$source_dir/LICENSE" "$stage/payload/DepotDownloader-LICENSE"
  for platform in "${platforms[@]}"; do
    (
      cd "$source_dir"
      DOTNET_CLI_HOME="$cache/dotnet-cli" NUGET_PACKAGES="$cache/nuget" DOTNET_NOLOGO=1 \
        "$dotnet_bin" publish DepotDownloader/DepotDownloader.csproj --disable-build-servers \
        -c Release -r "osx-$platform" --self-contained "${trim_options[@]}" -p:PublishSingleFile=true \
        -p:EnableCompressionInSingleFile=true -p:DebugType=none -p:DebugSymbols=false -o "$stage/$platform"
    )
    cp "$stage/$platform/DepotDownloader" "$stage/payload/SteamWorkshop-$platform"
  done
  mv "$stage/payload" "$payload"
}

if [[ ! -d "$payload" ]]; then build_payload; fi
mkdir -p "$helper_dest" "$resource_dest"
for platform in "${platforms[@]}"; do
  cp "$payload/SteamWorkshop-$platform" "$helper_dest/"
  codesign --force --sign - "$helper_dest/SteamWorkshop-$platform" 2>/dev/null
done
cp "$payload/DepotDownloader-LICENSE" "$payload/DepotDownloader-source.tar.gz" "$resource_dest/"
