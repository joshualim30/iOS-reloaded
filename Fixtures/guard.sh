#!/bin/bash
# Usage: Fixtures/guard.sh Demo.app|Demo.xcarchive RELEASE_BUILD_LOG_OR_SETTINGS
# Use a fresh Release build log or the matching xcodebuild -showBuildSettings output.
set -euo pipefail
export LC_ALL=C
fail() { echo "Release guard failed: $*" >&2; exit 1; }
if [[ $# != 2 ]]; then
  echo "Usage: Fixtures/guard.sh Demo.app|Demo.xcarchive RELEASE_BUILD_LOG_OR_SETTINGS" >&2
  exit 2
fi
artifact=${1%/}
settings=$2
[[ -s "$settings" && -f "$settings" ]] || fail "Expected a nonempty Release build log or settings file"
grep -Eq 'swiftc |swift-frontend |SWIFT_OPTIMIZATION_LEVEL[[:space:]]*=|SWIFT_ACTIVE_COMPILATION_CONDITIONS[[:space:]]*=|OTHER_SWIFT_FLAGS[[:space:]]*=' "$settings" ||
  fail "No Swift compiler invocation or Swift build settings found"
if grep -Eq -- 'HOT_RELOAD|-enable-implicit-dynamic|-enable-private-imports|DYLD_INSERT_LIBRARIES|IOS_RELOADED_(SESSION|TOKEN)|IOSReloadedLoader|CONFIGURATION = Debug' "$settings"; then
  fail "Debug configuration or hot flags in Release build log/settings"
fi
case "$artifact" in
  *.app) app=$artifact ;;
  *.xcarchive)
    apps=("$artifact"/Products/Applications/*.app)
    [[ ${#apps[@]} == 1 ]] || fail "Expected one app in the archive"
    app=${apps[0]}
    ;;
  *) fail "Expected an .app or .xcarchive" ;;
esac
[[ -d "$app" && -f "$app/Info.plist" ]] || fail "Missing application bundle or Info.plist"
exe=$(plutil -extract CFBundleExecutable raw "$app/Info.plist")
[[ -n "$exe" && "$exe" != */* && -f "$app/$exe" ]] || fail "Missing app executable"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Fixture has no legitimate dynamic replacements. Include every architecture in universal builds.
xcrun nm -arch all "$app/$exe" | xcrun swift-demangle >"$tmp/symbols"
xcrun otool -arch all -L "$app/$exe" >"$tmp/links"
if grep -Eq 'dynamically replaceable|ReloadHook|ObserveReload|ReloadCounter|onHotReload|IOSReloadedLoader|ios_reloaded_start|ios_reloaded_hot_marker|/Loader\.dylib' "$tmp/symbols" "$tmp/links"; then
  fail "Dynamic replacement, reload symbol or loader dependency present"
fi
# Also scan stripped and nested binaries for runtime constants and embedded load commands.
find "$app" \( -type f -o -type l \) -print0 >"$tmp/entries"
while IFS= read -r -d '' entry; do
  case "${entry##*/}" in
    *ReloadHook*|*Loader.dylib|*Loader.framework|*.debug.dylib|__preview.dylib|*Patch*.dylib)
      fail "Debug-only artifact: ${entry##*/}" ;;
  esac
  [[ ! -L "$entry" ]] || continue
  if grep -aEq 'ios-reloaded\.didApply|ios_reloaded_start|ios_reloaded_hot_marker|IOS_RELOADED_(TOKEN|SESSION)|IOSReloadedLoader|DYLD_INSERT_LIBRARIES|/Loader\.dylib|HOT_RELOAD' "$entry"; then
    fail "Reload marker found in ${entry##*/}"
  else
    [[ $? == 1 ]] || fail "Could not read ${entry##*/}"
  fi
done <"$tmp/entries"
echo "Release guard passed: $exe (bundle contents, symbols, linked libraries and compiler settings)"
