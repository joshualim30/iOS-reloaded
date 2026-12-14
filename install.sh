#!/bin/bash
# Install the host CLI and matching Simulator loader from this checkout.
set -euo pipefail

if [[ $# != 1 || "$1" != /* || "$1" == / || "$1" == *:* ]]; then
  echo 'Usage: ./install.sh /absolute/prefix (no colons in DYLD paths)' >&2
  exit 2
fi
prefix=${1%/}
cd "$(dirname "$0")"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
Loader/build.sh "$scratch/Loader.dylib"
codesign --verify --strict "$scratch/Loader.dylib"
options=(--scratch-path "$PWD/.build/installer" -c release -debug-info-format none)
./dev build "${options[@]}" --product ios-reloaded
bin=$(./dev build "${options[@]}" --show-bin-path)
"$bin/ios-reloaded" help >/dev/null

share="$prefix/share/ios-reloaded"
mkdir -p "$prefix/bin" "$share"
install -m 0644 "$scratch/Loader.dylib" Integration/ReloadHook.swift LICENSE NOTICE "$share/"
install -m 0755 "$bin/ios-reloaded" "$prefix/bin/"
codesign --verify --strict "$share/Loader.dylib"
"$prefix/bin/ios-reloaded" help >/dev/null
printf 'CLI: %s\nLoader: %s\nHook: %s\n' \
  "$prefix/bin/ios-reloaded" "$share/Loader.dylib" "$share/ReloadHook.swift"
