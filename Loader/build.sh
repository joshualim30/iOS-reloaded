#!/bin/bash
# Usage: Loader/build.sh /absolute/path/to/Loader.dylib [arm64|x86_64]
set -euo pipefail
output=${1:?Supply the output dylib path}
arch=${2:-$(uname -m)}
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported Simulator architecture" >&2; exit 2 ;; esac
if [[ "${IOS_RELOADED_DISABLE:-}" == 1 || -e "$HOME/.ios-reloaded/disabled" ]]; then
  echo "Reloading disabled" >&2
  exit 1
fi
root=$(cd "$(dirname "$0")" && pwd)
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
target="$arch-apple-ios17.0-simulator"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$(dirname "$output")"
xcrun --sdk iphonesimulator clang -target "$target" -isysroot "$sdk" -c "$root/start.c" -o "$tmp/start.o"
xcrun --sdk iphonesimulator swiftc -target "$target" -sdk "$sdk" -swift-version 6 \
  -module-cache-path "$tmp/cache" -parse-as-library -emit-library -module-name IOSReloadedLoader \
  -Xlinker -install_name -Xlinker @rpath/IOSReloadedLoader.dylib \
  "$root/Loader.swift" "$tmp/start.o" -o "$tmp/Loader.dylib"
codesign --force --sign - "$tmp/Loader.dylib"
mv -f "$tmp/Loader.dylib" "$output"
