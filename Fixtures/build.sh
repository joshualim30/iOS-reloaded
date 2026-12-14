#!/bin/bash
# Demo only. The host consumes the plain build log and final product path.
set -euo pipefail
cd "$(dirname "$0")"
mode=${1:-normal}
udid=${2:-${SIMULATOR_UDID:-}}
destination='generic/platform=iOS Simulator'
if [[ -n "$udid" ]]; then
  destination="platform=iOS Simulator,id=$udid"
fi
configuration=Debug
options=(
  -project Demo/Demo.xcodeproj -scheme Demo -destination "$destination"
  "COMPILATION_CACHE_ENABLE_CACHING=${COMPILATION_CACHE_ENABLE_CACHING:-YES}"
  COMPILER_INDEX_STORE_ENABLE=NO
)
case "$mode" in
  hot)
    if [[ "${IOS_RELOADED_DISABLE:-0}" == 1 || -e "$HOME/.ios-reloaded/disabled" ]]; then
      echo "Hot reload disabled. Use normal mode." >&2
      exit 1
    fi
    options+=(
      DEMO_HOT_CONDITIONS=HOT_RELOAD
      "DEMO_HOT_FLAGS=-Xfrontend -enable-implicit-dynamic -Xfrontend -enable-private-imports -v"
    )
    ;;
  normal) ;;
  release) configuration=Release ;;
  *) echo "Usage: Fixtures/build.sh [hot|normal|release] [simulator-UDID]" >&2; exit 2 ;;
esac
options+=(-configuration "$configuration")
if [[ "$mode" == hot ]]; then
  # A no-op Xcode build can omit SwiftDriver entirely. Save only the driver
  # invocation (never execute it), bound to this worktree and binary.
  umask 077
  mkdir -p ../.build
  cache=../.build/Demo.hot-job
  log=$(mktemp)
  pending=$(mktemp "$cache.XXXXXX")
  trap 'rm -f "$log" "$pending"' EXIT
  xcrun xcodebuild "${options[@]}" build 2>&1 | tee "$log"
else
  xcrun xcodebuild "${options[@]}" build
fi
products=$(xcrun xcodebuild "${options[@]}" -showBuildSettings |
  sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p')
if [[ -z "$products" || ! -x "$products/Demo.app/Demo" ]]; then
  echo "Could not locate the built Demo app." >&2
  exit 1
fi
if [[ "$mode" == hot ]]; then
  images=("$products/Demo.app/Demo")
  if [[ -f "$products/Demo.app/Demo.debug.dylib" ]]; then
    images+=("$products/Demo.app/Demo.debug.dylib")
  fi
  key=$( { pwd -P; xcrun -f swiftc; shasum -a 256 "${images[@]}"; } | shasum -a 256 )
  if grep -q 'builtin-SwiftDriver .*swiftc -module-name Demo ' "$log"; then
    echo "$key" >"$pending"
    grep 'builtin-SwiftDriver .*swiftc -module-name Demo ' "$log" >>"$pending"
    mv -f "$pending" "$cache"
  elif [[ -f "$cache" && "$(head -n 1 "$cache")" == "$key" ]]; then
    echo "Reusing SwiftDriver metadata for unchanged Demo image."
    tail -n +2 "$cache"
  else
    echo "No matching SwiftDriver metadata. A fresh hot build may be required." >&2
  fi
fi
echo "IOS_RELOADED_APP=$products/Demo.app"
