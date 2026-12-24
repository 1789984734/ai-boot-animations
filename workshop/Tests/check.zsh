#!/bin/zsh
# Run after zsh combined/build.sh. Only synthetic media and temporary account fixtures are used.
set -euo pipefail
cd "${0:A:h}/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

name=CodexAntigravityBootAnimation
contents="combined/build/$name.app/Contents"
helpers=("$contents"/Helpers/SteamWorkshop-*(N))
[[ "${helpers[*]}" == "$contents/Helpers/SteamWorkshop-arm64" ]] || {
  echo "Expected only the arm64 Steam downloader in the combined app" >&2
  exit 1
}
helper="${helpers[1]:A}"
for executable in "$contents/MacOS/$name" "$helper"; do
  [[ "$(lipo -archs "$executable")" == arm64 ]] || { echo "Expected arm64 only in $executable" >&2; exit 1; }
done

ffmpeg -nostdin -v error -f lavfi -i color=size=128x72:duration=1 -an -c:v libx264 "$tmp/sample.mp4"
swiftc -suppress-warnings macos/*.swift workshop/SteamWorkshop{,Diagnostics}.swift workshop/Tests/{Media,Diagnostic}Checks.swift -o "$tmp/check"
"$tmp/check" "$tmp/sample.mp4"

export DOTNET_CLI_HOME="$PWD/workshop/build/dotnet-cli" NUGET_PACKAGES="$PWD/workshop/build/nuget"
export DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
sdk=( "$PWD"/workshop/build/dotnet-*-*/dotnet )
tar -xzf "$contents/Resources/DepotDownloader-source.tar.gz" -C "$tmp"
cp workshop/Tests/PolicyChecks.cs "$tmp/DepotDownloader/DepotDownloader/"
cd "$tmp/DepotDownloader/DepotDownloader"
"$sdk[1]" build --disable-build-servers -p:StartupObject=DepotDownloader.PolicyChecks -p:NuGetAudit=false
"$sdk[1]" bin/Debug/net10.0/DepotDownloader.dll

# Check the actual single-file runtime, not just the untrimmed test assembly. No -app means no connection.
mv saved-session.fixture account.config
result=0
message=$(DOTNET_HOST_TRACE=1 DOTNET_HOST_TRACEFILE="$tmp/host.log" "$helper" -username test -remember-password 2>&1) || result=$?
grep -Fxq 'Property System.ComponentModel.DefaultValueAttribute.IsSupported = true' "$tmp/host.log" || {
  echo "Bundled downloader lacks DefaultValueAttribute support for Steam request headers" >&2
  exit 1
}
[[ "$result" == 1 && "$message" == "Error: -app not specified!" ]] || {
  echo "Bundled downloader failed to read the session fixture: $message" >&2
  exit 1
}
echo "Bundled downloader accepted the saved session format"

# A damaged local session must never look like a revoked login. No -app, so no connection.
printf '\377\377\377\377invalid-fixture' > account.config
result=0
message=$("$helper" -pubfile 123 -username test -remember-password 2>&1) || result=$?
[[ "$result" == 1 && "$message" == "WORKSHOP_ERROR sessionRead" ]] || {
  echo "Bundled downloader did not report a local session read failure" >&2
  exit 1
}
echo "Bundled downloader distinguished an unreadable session from an expired login"
