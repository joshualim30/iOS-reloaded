#!/bin/bash
# Use only a dedicated booted simulator. Replaces dev.iosreloaded.Discovery.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli=${2:-"$PWD/.build/debug/ios-reloaded"}
udid=${1:?Pass a dedicated simulator UUID}
[[ "$udid" =~ ^[A-Fa-f0-9-]{36}$ && "$cli" == /* && -x "$cli" ]]
scratch=$(mktemp -d)
cleanup() {
  if [[ -d "$scratch/checkout" ]]; then
    (cd "$scratch/checkout" && "$cli" stop) || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
mkdir "$scratch/checkout"
cp -R Fixtures/Demo "$scratch/checkout/My App"
cd "$scratch/checkout/My App"
sed -i '' '/ReloadHook.swift/d;/DEMO_HOT/d;/DEFINES_MODULE/d;s/dev.iosreloaded.Demo/dev.iosreloaded.Discovery/g' Demo.xcodeproj/project.pbxproj
sed -i '' '/#if DEBUG/,/#endif/d' App/{ScoreView,UIKitScreen}.swift
sed -i '' 's/private var count = State(wrappedValue: 0)/@State private var count = 0/;s/count.wrappedValue/count/g' App/ScoreView.swift
cd ..
swift='My App/App/ScoreView.swift'
cp "$swift" ../original
manifest() { find . -type f -exec shasum {} + | sort; }
manifest > ../before
field() { plutil -extract "result.structuredContent.$1" raw -o - - <<<"$result"; }
rpc() {
  result=$("$cli" mcp <<RPC | tail -1
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"smoke","version":"1"},"capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"hot_$1","arguments":$2}}
RPC
)
  echo "$result" | plutil -extract result.content.0.text raw -o - -
  [[ "$(field ok)" == true ]]
}
rpc discover '{}'
[[ "$(field containers.0.path)" == 'My App/Demo.xcodeproj' ]]
rpc setup "{\"simulator\":\"$udid\"}"
rpc start '{}'
[[ "$(field patchable)" == true ]]
rpc start '{}'
[[ "$(field patchable)" == true ]]
pid=$(field pid)
manifest | diff - ../before
sed -i '' 's/Hello, SwiftUI/Automatic/' "$swift"
rpc probe '{}'
[[ "$(field tier)" == compiled && "$(field loaded)" == false ]]
rpc status '{}'
[[ "$(field patches)" == 0 ]]
rpc apply '{}'
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]
cp ../original "$swift"
result=$("$cli" apply)
echo "$result"
[[ "$(plutil -extract pid raw -o - - <<<"$result")" == "$pid" ]]
# Moving both build roots leaves the old hot app intact. Never reinstall it.
project='My App/Demo.xcodeproj/project.pbxproj'
cp "$project" ../project
sed -i '' 's|PRODUCT_NAME =|OBJROOT = "$(SRCROOT)/build/Intermediates"; SYMROOT = "$(SRCROOT)/build"; PRODUCT_NAME =|' "$project"
if "$cli" apply > ../failure; then echo "Accepted a stale product path" >&2; exit 1; fi
grep -q 'Xcode product settings changed' ../failure
rpc status '{}'
[[ "$(field pid)" == "$pid" ]]
cp ../project "$project"
rpc stop '{}'
manifest | diff - ../before
echo "Automatic integration passed."
