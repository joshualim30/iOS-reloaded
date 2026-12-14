#!/bin/bash
# Offline preference checks only. Pass the CLI from a disposable installation.
set -euo pipefail
cli=${1:?Pass the absolute path to an installed ios-reloaded}
[[ $# == 1 && "$cli" == /* && -x "$cli" ]]
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'echo "Channel check failed at line $LINENO" >&2' ERR
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" IOS_RELOADED_DISABLE=1
mkdir "$HOME" "$scratch/Consumer App" "$scratch/other"
cd "$scratch/Consumer App"
echo 'struct Consumer {}' >Consumer.swift
echo '{}' >reload.json
cp -R "$scratch/Consumer App" ../before

check() {
  [[ "$(plutil -extract ok raw -o - - <<<"$3")" == true ]]
  [[ "$(plutil -extract channel raw -o - - <<<"$3")" == "$1" ]]
  [[ "$(plutil -extract branch raw -o - - <<<"$3")" == "$2" ]]
}
expect() {
  local result
  result=$("$cli" "${@:3}")
  check "$1" "$2" "$result"
}
expect release production channel
expect beta staging subscribe beta
(
  cd ../other
  expect beta staging channel
  expect dev development subscribe dev
)
expect dev development channel
reject() {
  local result
  if result=$("$cli" "$@"); then echo "Unexpected success for $*" >&2; exit 1; fi
  [[ "$(plutil -extract ok raw -o - - <<<"$result")" == false ]]
  expect dev development channel
}
reject subscribe nightly
reject subscribe release extra
reject channel extra
reject update --check extra
reject update --branch working
reject update  # disabled for this test

"$cli" mcp >../responses <<'RPC'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"smoke","version":"1"},"capabilities":{}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hot_channel"}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"hot_subscribe","arguments":{"channel":"beta"}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"hot_subscribe","arguments":{"channel":"nightly"}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"hot_subscribe","arguments":{"channel":"release","extra":"x"}}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"hot_channel"}}
RPC
field() { sed -n "${1}p" ../responses | plutil -extract "result.$2" "${3:-raw}" -o - -; }
check dev development "$(field 3 structuredContent json)"
check beta staging "$(field 4 structuredContent json)"
[[ "$(field 5 isError)" == true && "$(field 6 isError)" == true ]]
check beta staging "$(field 7 structuredContent json)"
(cd ../other && expect beta staging channel)

# Inspect network-capable tools by name without invoking either one.
for tool in hot_check_update hot_update; do
  i=0
  while name=$(field 2 "tools.$i.name") && [[ "$name" != "$tool" ]]; do i=$((i+1)); done
  [[ "$name" == "$tool" ]]
  schema="tools.$i.inputSchema"
  [[ "$(field 2 "$schema.type")" == object && "$(field 2 "$schema.additionalProperties")" == false ]]
  [[ "$(field 2 "$schema.properties" json)" == '{}' && "$(field 2 "$schema.required" json)" == '[]' ]]
done
diff -ru ../before .
echo "Offline CLI and MCP channel checks passed."
