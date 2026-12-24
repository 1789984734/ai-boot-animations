#!/bin/zsh
# Run after zsh combined/build.sh. Only synthetic media and temporary account fixtures are used.
set -euo pipefail
cd "${0:A:h}/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ffmpeg -nostdin -v error -f lavfi -i color=size=128x72:duration=1 -an -c:v libx264 "$tmp/sample.mp4"
swiftc -suppress-warnings macos/*.swift workshop/SteamWorkshop.swift workshop/Tests/MediaChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp/sample.mp4"

export DOTNET_CLI_HOME="$PWD/workshop/build/dotnet-cli" NUGET_PACKAGES="$PWD/workshop/build/nuget"
export DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
sdk=( "$PWD"/workshop/build/dotnet-*-*/dotnet )
tar -xzf combined/build/CodexAntigravityBootAnimation.app/Contents/Resources/DepotDownloader-source.tar.gz -C "$tmp"
cp workshop/Tests/PolicyChecks.cs "$tmp/DepotDownloader/DepotDownloader/"
cd "$tmp/DepotDownloader/DepotDownloader"
"$sdk[1]" build --disable-build-servers -p:StartupObject=DepotDownloader.PolicyChecks -p:NuGetAudit=false
"$sdk[1]" bin/Debug/net10.0/DepotDownloader.dll
