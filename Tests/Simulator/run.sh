#!/bin/bash
# Destructive only to the dedicated simulator's demo app. No UI automation.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli="$PWD/.build/debug/ios-reloaded"
udid=${1:?Pass the UUID of one dedicated booted iOS simulator}
[[ "$udid" =~ ^[A-Fa-f0-9-]{36}$ && -x "$cli" && -f .build/Loader.dylib ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
scratch=$(mktemp -d)
cleanup() {
  if [[ -f "$scratch/reload.json" ]]; then
    (cd "$scratch" && "$cli" stop) || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
cp -R Fixtures Integration "$scratch/"
mkdir "$scratch/.build"
cp .build/Loader.dylib "$scratch/.build/"
cd "$scratch"
"$cli" doctor
"$cli" init "$udid"
field() { plutil -extract "$1" raw -o - - <<<"$result"; }
expect() {
  result=$("$cli" "$1") || { echo "$result"; exit 1; }
  echo "$result"
  [[ "$(field tier)" == "$2" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
}
expect start rebuilt
[[ "$(field patchable)" == true ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
expect start rebuilt
[[ "$(field patchable)" == true ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
pid=$(field pid)
swift=Fixtures/Demo/App/ScoreView.swift
kit=Fixtures/Demo/App/UIKitScreen.swift
cp "$swift" original
sed -i '' 's/Hello, SwiftUI/First edit/' "$swift"
expect apply patched
[[ "$(field pid)" == "$pid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
sed -i '' 's/First edit/Second edit/' "$swift"
"$cli" mcp >responses <<'RPC'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"smoke","version":"1"},"capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hot_apply","arguments":{}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"hot_status"}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"hot_logs"}}
RPC
result=$(sed -n '3p' responses)
echo "$result"
[[ "$(field result.structuredContent.tier)" == patched && "$(field result.structuredContent.pid)" == "$pid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
result=$(sed -n '4p' responses)
[[ "$(field result.structuredContent.patches)" == 2 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
result=$(sed -n '5p' responses)
[[ "$(field result.structuredContent.ok)" == true ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
cp original "$swift"
expect apply patched
sed -i '' 's/Hello, UIKit/Updated UIKit/' "$kit"
expect apply patched
[[ "$(field pid)" == "$pid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
echo 'struct {' >>"$swift"
if "$cli" apply; then exit 1; fi
sed 's/+= 1/+= missingValue/' original >"$swift"
if "$cli" apply >failure; then exit 1; fi
grep -q missingValue failure
sed 's/+= 1/+= 2/' original >"$swift"
expect apply patched
[[ "$(field pid)" == "$pid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
xcrun simctl terminate "$udid" dev.iosreloaded.Demo
expect apply relaunched
[[ "$(field pid)" != "$pid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
sed -i '' 's/struct ScoreView: View {/struct ScoreView: View { var extra = 0/' "$swift"
expect apply rebuilt
# Simulate the loader no longer servicing its inbox.
inbox=$(plutil -extract directory raw -o - .ios-reloaded/session.json)
[[ "$inbox" == */tmp/ios-reloaded-* ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
touch "$inbox/disabled"
sed -i '' 's/Updated UIKit/Recovered UIKit/' "$kit"
expect apply rebuilt
[[ "$(field reason)" == "Patch not acknowledged:"* ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
expect apply unchanged
# Reproduce an ordinary build/install outside the tool. It may relocate tmp.
previous=$(plutil -extract directory raw -o - .ios-reloaded/session.json)
Fixtures/build.sh normal "$udid" >normal.log 2>&1
app=$(sed -n 's/^IOS_RELOADED_APP=//p' normal.log)
xcrun simctl terminate "$udid" dev.iosreloaded.Demo
xcrun simctl install "$udid" "$app"
if "$cli" apply; then echo "Unexpected injection after normal install" >&2; exit 1; fi
# Recovery from an interrupted apply must also respect an external reinstall.
state=.ios-reloaded/session.json
plutil -convert binary1 "$state"
plutil -replace requiresRebuild -bool YES "$state"
plutil -convert json "$state"
if "$cli" apply >failure; then echo "Recovery replaced a normal install" >&2; exit 1; fi
grep -Eq 'Installed application changed|Missing hot Debug Simulator marker' failure
cmp "$app/Demo" "$(xcrun simctl get_app_container "$udid" dev.iosreloaded.Demo app)/Demo"
"$cli" stop
[[ ! -e .ios-reloaded/session.json && ! -e "$inbox" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
data=$(xcrun simctl get_app_container "$udid" dev.iosreloaded.Demo data)
[[ ! -e "$data/tmp/${inbox##*/}" ]] || { echo "Inbox survived reinstall" >&2; exit 1; }
test ! -e "$data/tmp/${previous##*/}"
echo "Simulator transport and recovery passed. Check visual state separately."
