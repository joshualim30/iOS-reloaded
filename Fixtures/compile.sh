#!/bin/bash
# Standalone compiler probe. Does not require a booted simulator or Xcode build service.
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
out=${1:?Usage: Fixtures/compile.sh OUTPUT_DIRECTORY [hot|normal|release]}
mode=${2:-hot}
if [[ "$mode" == hot && ( "${IOS_RELOADED_DISABLE:-0}" == 1 || -e "$HOME/.ios-reloaded/disabled" ) ]]; then
  echo "Hot reload disabled. Use normal mode." >&2
  exit 1
fi
mkdir -p "$out/Demo.app" "$out/Modules" "$out/ModuleCache"
out=$(cd "$out" && pwd)
compiler=$(xcrun --sdk iphonesimulator --find swiftc)
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
flags=()
case "$mode" in
  hot|normal) flags=(-Onone -D DEBUG -enable-testing -g) ;;
  release) flags=(-O) ;;
  *) echo "Expected hot, normal or release" >&2; exit 2 ;;
esac
if [[ "$mode" == hot ]]; then
  flags+=(-D HOT_RELOAD -Xfrontend -enable-implicit-dynamic -Xfrontend -enable-private-imports -v)
fi
args=(
  "$compiler" -module-name Demo -parse-as-library -swift-version 5
  -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk"
  -module-cache-path "$out/ModuleCache" -emit-module -emit-module-path "$out/Modules/Demo.swiftmodule"
  "${flags[@]}" "$root"/Demo/App/*.swift "$(dirname "$root")/Integration/ReloadHook.swift"
  -emit-executable -o "$out/Demo.app/Demo"
)
printf '%q ' "${args[@]}"
printf '\n'
"${args[@]}" 2>&1
plist="$out/Demo.app/Info.plist"
cp "$root/Demo/Info.plist" "$plist"
plutil -replace CFBundleExecutable -string Demo "$plist"
plutil -replace CFBundleName -string Demo "$plist"
plutil -replace CFBundleIdentifier -string dev.iosreloaded.Demo "$plist"
plutil -insert MinimumOSVersion -string 17.0 "$plist"
codesign --force --sign - "$out/Demo.app"
echo "IOS_RELOADED_APP=$out/Demo.app"
