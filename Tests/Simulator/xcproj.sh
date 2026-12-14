#!/bin/bash
# Xcode 27 JSON project with two synchronized folders and a custom product name.
# Only use a dedicated, booted iOS 18+ simulator. Replaces dev.iosreloaded.FormatTest.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli=${2:-"$PWD/.build/debug/ios-reloaded"}
udid=${1:?Pass a dedicated simulator UUID}
[[ "$udid" =~ ^[A-Fa-f0-9-]{36}$ && "$cli" == /* && -x "$cli" ]]
scratch=$(mktemp -d)
cd "$scratch"
trap '"$cli" stop || true; rm -rf "$scratch"' EXIT
mkdir App Peer Test.xcodeproj
cat > Test.xcodeproj/project.xcproj <<'JSON'
{
  "products-group": null,
  "files": [
    {"kind":"folder","path":"App","target-membership":["Test"]},
    {"kind":"folder","path":"Peer","target-membership":["Peer"]}
  ],
  "default-configuration":"Release",
  "configurations":[{"name":"Debug"},{"name":"Release"}],
  "localizations":{"development":"en","supported":["en","Base"]},
  "build-settings":{
    "IPHONEOS_DEPLOYMENT_TARGET":"18.0","SDKROOT":"iphoneos","SWIFT_VERSION":"5.0",
    "SWIFT_OPTIMIZATION_LEVEL":"-Onone","SWIFT_ACTIVE_COMPILATION_CONDITIONS":"DEBUG",
    "GENERATE_INFOPLIST_FILE":"YES","OTHER_SWIFT_FLAGS":"$(inherited) -DAPP_SETTING"
  },
  "targets":[
    {"id":"101010101010101010101010","name":"Test","product-type":"application",
     "build-phases":["compile-sources","frameworks","resources"],
     "build-settings":{"PRODUCT_BUNDLE_IDENTIFIER":"dev.iosreloaded.FormatTest",
                       "PRODUCT_NAME":"Test Debug","PRODUCT_MODULE_NAME":"Test"}},
    {"id":"202020202020202020202020","name":"Peer","product-type":"application",
     "build-phases":["compile-sources","frameworks","resources"],
     "build-settings":{"PRODUCT_BUNDLE_IDENTIFIER":"dev.iosreloaded.FormatPeer","PRODUCT_NAME":"Peer"}}
  ]
}
JSON
cat > App/Entry.swift <<'SWIFT'
import SwiftUI
#if !APP_SETTING || !DEBUG
#error("Missing inherited Debug settings")
#endif
@main struct TestApp: App {
    var body: some Scene { WindowGroup { TestView() } }
}
SWIFT
cat > App/TestView.swift <<'SWIFT'
import SwiftUI
struct TestView: View {
    var body: some View { Text("Before") }
}
SWIFT
cat > Peer/Other.swift <<'SWIFT'
import SwiftUI
@main struct PeerApp: App {
    var body: some Scene { WindowGroup { Text("Peer") } }
}
SWIFT
call() {
  result=$("$cli" "$@") || { echo "$result" >&2; exit 1; }
  echo "$result"
}
field() { plutil -extract "$1" raw -o - - <<<"$result"; }
call setup "$udid" Test.xcodeproj Test
[[ "$(field product)" == */"Test Debug.app" && "$(field module)" == Test ]]
call start
[[ "$(field patchable)" == true && "$(field instrumentedBodies)" == 1 ]]
pid=$(field pid)
sed -i '' 's/"Before"/"After"/' App/TestView.swift
call apply
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]
echo >>Test.xcodeproj/project.xcproj
if result=$("$cli" probe); then echo "$result"; exit 1; fi
[[ "$(field tier)" == wouldRebuild ]]
echo 'JSON project membership, custom product, patch and project watch passed.'
