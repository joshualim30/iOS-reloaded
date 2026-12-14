#!/bin/bash
# Exercise the real transformer and Swift runtime on macOS without booting a simulator.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/ios-reloaded-runtime.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
compiler="$(xcrun --find swiftc)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
host="$(dirname "$compiler")/../lib/swift/host"
cp "$repo"/Tests/Runtime/*.swift "$scratch/"
cd "$scratch"
swiftc_host() { "$compiler" -sdk "$sdk" -module-cache-path "$PWD/cache" "$@"; }
swiftc_host -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" \
    "$repo"/Sources/Transformer/*.swift Generate.swift -o generate
./generate
# Adapt only the platform guard and the app container for this temporary macOS host.
sed '1,3d;s/NSHomeDirectory()/FileManager.default.currentDirectoryPath/' "$repo/Loader/Loader.swift" > Loader.swift
swiftc_host -module-name RuntimeProbe -emit-executable -emit-module \
    -emit-module-path RuntimeProbe.swiftmodule -Xfrontend -enable-implicit-dynamic \
    -Xfrontend -enable-private-imports Score.swift Runner.swift Transport.swift Loader.swift -o runner
for color in red green blue; do
    swiftc_host -emit-library -I . -Xlinker -undefined -Xlinker dynamic_lookup \
        -module-name "Patch_$color" "$color.swift" -o "$color.dylib"
done
export IOS_RELOADED_SESSION="$(uuidgen)"
export IOS_RELOADED_TOKEN="$(openssl rand -hex 32)"
./runner "$PWD/red.dylib" "$PWD/green.dylib" "$PWD/blue.dylib"
