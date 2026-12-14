#!/bin/bash
# Install the host CLI and matching Simulator loader from this checkout.
set -euo pipefail

if [[ $# != 1 || "$1" != /* || "$1" == / || "$1" == *:* ]]; then
  echo 'Usage: ./install.sh /absolute/prefix (no colons in DYLD paths)' >&2
  exit 2
fi
prefix=${1%/}
cd "$(dirname "$0")"

# A source archive can be unpacked inside an unrelated Git checkout.
checkout_revision() {
  local top head changes
  if top=$(git rev-parse --show-toplevel 2>/dev/null) && [[ "$top" -ef . ]] &&
     git ls-files --error-unmatch -- install.sh Package.swift Sources/CLI/main.swift >/dev/null 2>&1 &&
     head=$(git rev-parse --verify HEAD 2>/dev/null) && [[ "$head" =~ ^[0-9a-f]{40}$ ]] &&
     changes=$(git status --porcelain=v1 --untracked-files=all --ignore-submodules=none 2>/dev/null) &&
     [[ -z "$changes" ]]; then
    printf '%s\n' "$head"
  else
    printf 'unversioned\n'
  fi
}
revision=$(checkout_revision)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
Loader/build.sh "$scratch/Loader.dylib"
codesign --verify --strict "$scratch/Loader.dylib"
options=(--scratch-path "$PWD/.build/installer" -c release -debug-info-format none)
./dev build "${options[@]}" --product ios-reloaded
bin=$(./dev build "${options[@]}" --show-bin-path)
"$bin/ios-reloaded" help >/dev/null
if [[ "$(checkout_revision)" != "$revision" ]]; then revision=unversioned; fi
printf '%s\n' "$revision" >"$scratch/REVISION"

share="$prefix/share/ios-reloaded"
mkdir -p "$prefix/bin" "$share"
install -m 0644 "$scratch/Loader.dylib" Integration/ReloadHook.swift LICENSE NOTICE "$share/"
install -m 0755 "$bin/ios-reloaded" "$prefix/bin/"
codesign --verify --strict "$share/Loader.dylib"
"$prefix/bin/ios-reloaded" help >/dev/null
install -m 0644 "$scratch/REVISION" "$share/"
printf 'CLI: %s\nLoader: %s\nHook: %s\n' \
  "$prefix/bin/ios-reloaded" "$share/Loader.dylib" "$share/ReloadHook.swift"
