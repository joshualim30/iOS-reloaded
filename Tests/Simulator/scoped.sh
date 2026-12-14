#!/bin/bash
# Dedicated, booted simulator only. Replaces dev.iosreloaded.Scoped.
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
trap 'echo "Scoped integration failed at line $LINENO" >&2' ERR
mkdir "$scratch/checkout"
cp -R Fixtures/Demo "$scratch/checkout/My App"
cd "$scratch/checkout/My App"

# Build a sibling app as a dependency, without embedding it. Its separate
# output lets us check that Xcode actually compiled the second @main.
cat >Peer.swift <<'SWIFT'
import SwiftUI
#if HOT_RELOAD
#error("Hot reload leaked into the sibling app")
#endif
@main struct Peer: App {
    var body: some Scene { WindowGroup { Text("Peer") } }
}
SWIFT

mkdir -p Packages/LocalGreeting/Sources/LocalGreeting
cat >Packages/LocalGreeting/Package.swift <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "LocalGreeting",
    products: [.library(name: "LocalGreeting", targets: ["LocalGreeting"])],
    targets: [.target(name: "LocalGreeting")]
)
SWIFT
cat >Packages/LocalGreeting/Sources/LocalGreeting/Greeting.swift <<'SWIFT'
#if HOT_RELOAD
#error("Hot reload leaked into the Swift package")
#endif
public enum Greeting {
    public static var title: String { "Package greeting" }
}
SWIFT

# Extend the fixture's existing PBX groups, build phases and target graph.
cat >../../objects <<'PBX'
    900000000000000000000001 = {isa = PBXFileReference; explicitFileType = wrapper.application; path = Peer.app; sourceTree = BUILT_PRODUCTS_DIR; };
    900000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Peer.swift; sourceTree = "<group>"; };
    900000000000000000000003 = {isa = PBXBuildFile; fileRef = 900000000000000000000002; };
    900000000000000000000004 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (900000000000000000000003,); runOnlyForDeploymentPostprocessing = 0; };
    900000000000000000000005 = {isa = XCConfigurationList; buildConfigurations = (900000000000000000000006, 900000000000000000000007,); defaultConfigurationName = Release; };
    900000000000000000000006 = {isa = XCBuildConfiguration; name = Debug; buildSettings = {
        GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = dev.iosreloaded.Peer;
        PRODUCT_NAME = Peer; CONFIGURATION_BUILD_DIR = "$(SRCROOT)/../../peer-build";
    }; };
    900000000000000000000007 = {isa = XCBuildConfiguration; name = Release; buildSettings = {
        GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = dev.iosreloaded.Peer; PRODUCT_NAME = Peer;
    }; };
    900000000000000000000008 = {
        isa = PBXNativeTarget; name = Peer; productName = Peer; productType = "com.apple.product-type.application";
        productReference = 900000000000000000000001; buildConfigurationList = 900000000000000000000005;
        buildPhases = (900000000000000000000004,); buildRules = (); dependencies = ();
    };
    900000000000000000000009 = {isa = PBXContainerItemProxy; containerPortal = 800000000000000000000001; proxyType = 1; remoteGlobalIDString = 900000000000000000000008; remoteInfo = Peer; };
    90000000000000000000000A = {isa = PBXTargetDependency; target = 900000000000000000000008; targetProxy = 900000000000000000000009; };
    90000000000000000000000B = {isa = XCLocalSwiftPackageReference; relativePath = "Packages/LocalGreeting"; };
    90000000000000000000000C = {isa = XCSwiftPackageProductDependency; package = 90000000000000000000000B; productName = LocalGreeting; };
    90000000000000000000000D = {isa = PBXBuildFile; productRef = 90000000000000000000000C; };
PBX
sed -i '' '
  /ReloadHook.swift/d
  /DEMO_HOT/d
  /DEFINES_MODULE/d
  s/dev.iosreloaded.Demo/dev.iosreloaded.Scoped/g
  /^[[:space:]]*objects = {/r ../../objects
  s/children = (200000000000000000000006/children = (900000000000000000000001, 200000000000000000000006/
  s|300000000000000000000002 /\* App \*/,|& 900000000000000000000002,|
  s/dependencies = ();/dependencies = (90000000000000000000000A,); packageProductDependencies = (90000000000000000000000C,);/
  /isa = PBXFrameworksBuildPhase/s/files = ();/files = (90000000000000000000000D,);/
  s/targets = (/packageReferences = (90000000000000000000000B,); targets = (900000000000000000000008, /
' Demo.xcodeproj/project.pbxproj
sed -i '' '/#if DEBUG/,/#endif/d' App/{ScoreView,UIKitScreen}.swift
sed -i '' 's/import SwiftUI/import SwiftUI\
import LocalGreeting/;s/Text("Hello, SwiftUI")/Text(Greeting.title)/' App/ScoreView.swift
cd ..
view='My App/App/ScoreView.swift'
dependency='My App/Packages/LocalGreeting/Sources/LocalGreeting/Greeting.swift'
cp "$view" ../original
cp "$dependency" ../greeting
manifest() {
  find . \( -name xcuserdata -o -name '*.xcworkspace' -o -name .swiftpm -o -name .build \) -prune \
    -o -type f -exec shasum -a 256 {} + | sort
}
manifest >../before

# Exercise a custom wrapper from the checkout root. Keep its logs outside
# the project and pass Xcode's stdout through unchanged, including JSON.
export IOS_RELOADED_XCODEBUILD="$scratch/custom build"
cat >"$IOS_RELOADED_XCODEBUILD" <<'BASH'
#!/bin/bash
set -euo pipefail
base=$(dirname "$0")
[[ . -ef "$base/checkout" ]] || { echo "Incorrect working directory: $PWD" >&2; exit 1; }
for arg in "$@"; do
  case "$arg" in
    -derivedDataPath|-target|CODE_SIGNING_ALLOWED=NO) echo "Unexpected override: $arg" >&2; exit 1 ;;
    -json) echo "warning: wrapper diagnostics belong on stderr" >&2 ;;
  esac
done
set -- "$@" -jobs 2 -clonedSourcePackagesDirPath "$base/packages" COMPILATION_CACHE_ENABLE_CACHING=YES
echo "$*" >>"$base/invocations"
if [[ " $* " == *" build "* ]]; then
  /usr/bin/xcrun xcodebuild "$@" | tee -a "$base/build.log"
else
  exec /usr/bin/xcrun xcodebuild "$@"
fi
BASH
chmod +x "$IOS_RELOADED_XCODEBUILD"
field() { plutil -extract "$1" raw -o - - <<<"$result"; }
call() {
  result=$("$cli" "$@") || { echo "$result" >&2; exit 1; }
  echo "$result"
}
call discover
grep -qw -- -list ../invocations
plutil -extract containers.0.schemes json -o - - <<<"$result" | grep -q '"Demo"'
call setup "$udid" 'My App/Demo.xcodeproj' Demo
[[ "$(field bundle)" == dev.iosreloaded.Scoped && "$(field module)" == Demo ]]
grep -qw -- -showBuildSettings ../invocations
unset IOS_RELOADED_XCODEBUILD # the selected wrapper must persist across processes
for pass in 1 2; do
  call start
  [[ "$(field tier)" == rebuilt && "$(field patchable)" == true ]]
  test -x ../peer-build/Peer.app/Peer
done
pid=$(field pid)
grep -Eq '(^| )build( |$)' ../invocations
grep -qw -- -version ../invocations
manifest | diff - ../before
sed -i '' 's/Text(Greeting.title)/Text(Greeting.title + " edited")/' "$view"
call probe
[[ "$(field tier)" == compiled && "$(field loaded)" == false ]]
call status
[[ "$(field patches)" == 0 && "$(field pid)" == "$pid" ]]
call apply
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]
cp ../original "$view"
call apply
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]

# The package's getter is syntactically patchable but belongs to another module.
sed -i '' 's/Package greeting/Changed greeting/' "$dependency"
if result=$("$cli" probe); then echo "Package edit accepted: $result" >&2; exit 1; fi
echo "$result"
[[ "$(field tier)" == wouldRebuild && "$(field loaded)" == false ]]
call status
[[ "$(field patches)" == 2 && "$(field pid)" == "$pid" ]]
call apply
[[ "$(field tier)" == rebuilt && "$(field pid)" != "$pid" && "$(field patchable)" == true ]]
call status
[[ "$(field patches)" == 0 ]]
cp ../greeting "$dependency"
call apply
[[ "$(field tier)" == rebuilt && "$(field patchable)" == true ]]
pid=$(field pid)
sed -i '' 's/Text(Greeting.title)/Text(Greeting.title + " after rebuild")/' "$view"
call apply
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]
cp ../original "$view"
call apply
[[ "$(field tier)" == patched && "$(field pid)" == "$pid" ]]
call probe
[[ "$(field tier)" == unchanged ]]
call stop
manifest | diff - ../before

# A preliminary ordinary build may populate the file list. Inspect every
# emitted SwiftDriver job, allowing ordinary Demo jobs alongside hot ones.
awk '
  /builtin-SwiftDriver --/ && / -module-name (Demo|Peer|LocalGreeting) / {
    for (i=1; i<NF; i++) if ($i == "-module-name") { name=$(i+1); break }
    hot = / -D *HOT_RELOAD /
    dynamic = / -enable-implicit-dynamic /
    imports = / -enable-private-imports /
    if (name == "Demo" && !hot && !dynamic && !imports) next
    if (!/ -D *DEBUG / || (name == "Demo" ? !(hot && dynamic && imports) : hot || dynamic || imports)) {
      print "Unexpected SwiftDriver flags for " name > "/dev/stderr"
      bad=1
    }
    seen[name]=1
  }
  END {
    if (!(seen["Demo"] && seen["Peer"] && seen["LocalGreeting"])) {
      print "Missing hot Demo or dependency SwiftDriver job" > "/dev/stderr"
      exit 1
    }
    exit bad
  }
' ../build.log
echo "Scoped automatic integration passed for an app, sibling app and linked local package."
