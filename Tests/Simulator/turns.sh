#!/bin/bash
# Two disposable checkout roots, one booted simulator. Requires ./verify first.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli=${IOS_RELOADED_CLI:-"$PWD/.build/debug/ios-reloaded"}
udid=${1:?Pass one dedicated, booted iOS simulator UUID}
scratch=$(mktemp -d)
unset IOS_RELOADED_AGENT
agent() { (cd "$scratch/$1" && IOS_RELOADED_AGENT="$2" "$cli" "$3"); }
cleanup() {
  for root in a b; do
    if [[ -f "$scratch/$root/.ios-reloaded/session.json" ]]; then
      agent "$root" "$root" stop || true
    fi
  done
  rm -rf "$scratch"
}
trap cleanup EXIT
for root in a b; do
  mkdir -p "$scratch/$root/.build"
  cp -R Fixtures Integration "$scratch/$root/"
  if [[ -z ${IOS_RELOADED_CLI:-} ]]; then cp .build/Loader.dylib "$scratch/$root/.build/"; fi
  (cd "$scratch/$root" && "$cli" init "$udid")
  sed -i '' "s/Hello, SwiftUI/Checkout $root/" "$scratch/$root/Fixtures/Demo/App/ScoreView.swift"
done

# Exactly one contender may build and install. Either may win.
agent a a acquire >"$scratch/a.out" & first=$!
agent b b acquire >"$scratch/b.out" & second=$!
wait "$first" || true
wait "$second" || true
cat "$scratch/"*.out
value() { plutil -extract "$1" raw -o - "$2"; }
if [[ $(value tier "$scratch/a.out") == rebuilt ]]; then winner=a; next=b
else winner=b; next=a; fi
test "$(value tier "$scratch/$winner.out")" = rebuilt
test "$(value tier "$scratch/$next.out")" = busy
test ! -e "$scratch/$next/.ios-reloaded/session.json"
pid=$(value pid "$scratch/$winner.out")
for op in stop apply start acquire release; do
  if agent "$winner" outsider "$op"; then echo "Unexpected access to $op"; exit 1; fi
done
agent "$winner" "$winner" acquire | grep -q '"tier":"renewed"'
sed -i '' 's/Checkout/Patched/' "$scratch/$winner/Fixtures/Demo/App/ScoreView.swift"
agent "$winner" "$winner" apply >"$scratch/update"
test "$(value tier "$scratch/update")" = patched
test "$(value pid "$scratch/update")" = "$pid"
agent "$winner" "$winner" release
test ! -e "$scratch/$winner/.ios-reloaded/session.json"

# A persistent MCP client gets a new baseline. The previous patch cannot replay.
(cd "$scratch/$next" && "$cli" mcp) >"$scratch/mcp" <<'RPC'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"hot_acquire"}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hot_status"}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"hot_release"}}
RPC
field() { sed -n "${1}p" "$scratch/mcp" | value "result.structuredContent.$2" -; }
test "$(field 2 tier)" = rebuilt
test "$(field 2 pid)" != "$pid"
test "$(field 3 reservation)" = owned
test "$(field 3 patches)" = 0
test "$(field 4 stopped)" = true
test ! -e "$scratch/$next/.ios-reloaded/session.json"
echo 'Concurrent CLI acquisition, owner checks, patch and MCP handoff passed.'
