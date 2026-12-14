# iOS-reloaded

A local Swift hot-reload tool for **iOS Simulator, Debug only**. Edit a method or computed property in a running app, apply the change, and let the app decide what to redraw. CLI and MCP use the same session. Experimental. Accepts Xcode 27.x with Apple Swift 6.4.x. See the [tested combinations](VALIDATION.md).

[Install locally](Distribution/Installation.md) · [Simulator checks](Fixtures/README.md) · [Validation results](VALIDATION.md)

## How it fits together

SwiftPM builds one **Mac command-line tool**. Run it directly, or let an MCP client launch the same executable with `mcp` over stdio. The Mac compiles and signs patches. In the **Debug simulator app**, a separately built loader verifies the patches, loads them and posts a notification. Automatic mode supplies SwiftUI observation through temporary compiler inputs. Manual mode uses a source hook. There is no package dependency in the app, network listener or background service.

For regular use, [install the CLI locally](Distribution/Installation.md). For source builds, use `./dev build` and `./dev test`. The `./dev` wrapper sets `SWIFT_EXEC` using `xcrun -f swiftc` so SwiftSyntax comes from the selected Xcode. Direct SwiftPM invocations without that variable assume `/Applications/Xcode.app`.

## Update channels

The CLI and MCP share one subscription per macOS user across all app checkouts. The default is **release**. Subscribing saves a preference locally. Checks and installs run only when requested.

| Channel | Git branch | Select from the CLI |
| --- | --- | --- |
| release | `production` | `ios-reloaded subscribe release` |
| beta | `staging` | `ios-reloaded subscribe beta` |
| dev | `development` | `ios-reloaded subscribe dev` |

| Action | CLI | MCP |
| --- | --- | --- |
| Show the subscription and installed revision offline | `ios-reloaded channel` | `hot_channel` |
| Select a channel, for example beta | `ios-reloaded subscribe beta` | `hot_subscribe` with `{"channel":"beta"}` |
| Compare with GitHub without installing | `ios-reloaded update --check` | `hot_check_update` |
| Build and install the selected branch | `ios-reloaded update` | `hot_update` |

An available update means the commits differ. Switching channels can move you to an older build. Stop sessions in **all** checkouts before installing. An update downloads and runs the [upstream project's](https://github.com/joshualim30/iOS-reloaded) installer using your selected Xcode. Restart MCP servers after a change. See [installation details](Distribution/Installation.md#updating) for first-time setup and recovery.

## Automatic SwiftUI setup

From the root of a trusted app checkout with an installed CLI and a booted iOS simulator, run the following.

```sh
ios-reloaded discover    # optional inventory
ios-reloaded setup
ios-reloaded start
# Edit and save an existing view body.
ios-reloaded probe       # optional compile check
ios-reloaded apply
ios-reloaded stop
```

Discovery searches up to four folders deep for projects and workspaces, skips common dependency and build directories, and asks Xcode for schemes. Setup chooses a unique project, scheme and booted iOS simulator. Resolve ambiguity with `ios-reloaded setup UDID 'relative/path/App.xcodeproj' Scheme`. Review the bundle and simulator before starting. Xcode can run project scripts and generate its own metadata.

Automatic mode accepts an `.xcodeproj` containing either `project.pbxproj` or `project.xcproj`. Select a scheme with one iOS Simulator app, iOS 17+, Debug, `DEBUG` and `-Onone`. The app needs one supported SwiftUI `@main` App and at least one supported View. Use [manual integration](#connect-an-app) for workspaces, UIKit callbacks or unsupported builds. An existing `reload.json` selects manual mode.

For **multiple targets or Swift packages**, the first start can run an extra ordinary scheme build to get the selected app’s Swift file list. Xcode resolves the hot flags for that app only. Other targets can have their own entry points. The scheme still builds dependencies and uses the project's signing settings. Setup reports the target, module, product path, bundle ID and simulator. Stop and repeat setup after upgrading from a previous CLI.

If the project requires a build wrapper, set `IOS_RELOADED_XCODEBUILD` to its absolute executable path **before discovery and setup**, including in the MCP server environment. For example, `export IOS_RELOADED_XCODEBUILD="/absolute/path/to/build-wrapper"`. Setup remembers this path. Run from the checkout root. The wrapper must use the same Xcode as the CLI and forward arguments for `-version`, `-list -json`, `-showBuildSettings -json` and scheme builds. Send diagnostics to stderr and leave SwiftDriver commands visible. Automatic mode keeps the existing DerivedData location. Resolve packages using the project’s usual workflow first.

For the hot build only, SwiftSyntax inserts an observation read in supported top-level, non-generic SwiftUI structs with a simple `var body: some View` getter. A compiler filesystem overlay supplies generated copies and a refresh signal to Xcode. The originals, project and DerivedData location stay in place. The signal is shared, so a patch can refresh multiple participating views. SwiftUI identity changes can reset child state. The snapshot covers Swift files under the source root, the detected project file, explicit Info.plist and existing `Packages/` folders under the source or checkout root. Other external dependencies, resources and generated files may go unnoticed. Use `start` after changing those, or add explicit watches in manual mode. Use a normal Xcode build for final verification.

On large apps, keep supported body edits in one app file per patch. A watched package change, edits in multiple files or a new type or stored property can require a full scheme build, install and relaunch. Run `probe` first to check for `wouldRebuild` without losing state.

## Try the demo

Use a Mac with full Xcode selected, a matching iOS Simulator runtime, and one booted iPhone Simulator you own. Run from the checkout root.

```sh
./verify
xcrun simctl list devices booted
.build/debug/ios-reloaded doctor
.build/debug/ios-reloaded init YOUR_SIMULATOR_UDID
.build/debug/ios-reloaded start
```

`./verify` builds the CLI, injected loader and Demo, runs XCTest and macOS runtime checks, compiles SwiftUI and UIKit patches, and checks ordinary Debug and Release isolation. It took about 35 seconds on one Apple Silicon Mac. It doesn't boot a simulator. The start command invokes the fixture's Xcode wrapper, installs the demo and waits for the injected loader.

1. Tap **Add one** twice on the SwiftUI tab.
2. Change **Hello, SwiftUI** in `Fixtures/Demo/App/ScoreView.swift`. Save and run `.build/debug/ios-reloaded apply`.
3. Look for `"tier":"patched"`, the new headline, and a count of **2**. Revert the text and apply again.
4. Repeat on the UIKit tab by editing the string in `DemoController.refresh()` in `Fixtures/Demo/App/UIKitScreen.swift`.
5. Add a stored property and apply. Expect `rebuilt` and loss of transient state. Undo your fixture changes.
6. Run `.build/debug/ios-reloaded stop`. This removes local session data. Relaunch normally to discard resident code. Shut down the dedicated simulator when finished.

Use `doctor` for toolchain and simulator service access, `status` for the session and `logs` for recent outcomes. For a direct compiler baseline independent of Xcode build logs, change the build array in the generated reload.json to `["./Fixtures/compile.sh", "../.build/direct", "hot"]` before start. This path is a fixture diagnostic and doesn't exercise the Xcode compilation cache.

## Connect an app

- Build with `./dev build` and `Loader/build.sh "$PWD/.build/Loader.dylib"` in this checkout. Run the CLI from the consumer worktree. Use absolute paths to the built binary and loader. The CLI uses the selected Xcode's SwiftSyntax libraries.
- Copy `Integration/ReloadHook.swift` into the app target. Keep the hook and all usage behind `#if DEBUG && HOT_RELOAD && os(iOS) && targetEnvironment(simulator)`. No package dependency. No change to ordinary Debug, Release or Preview launches.
- SwiftUI views opt in by declaring `@ObserveReload private var reload` and reading `let _ = reload` in body. UIKit can retain a `ReloadHook.observe { [weak self] in self?.refresh() }` token and remove it at teardown. Use `.onHotReload` for custom callbacks. A root modifier cannot guarantee redraw of arbitrary descendants.
- Generate a template with `init UDID` and edit the untracked `reload.json`. Set module, bundle, simulator, loader, sources (app Swift directories), watch (additional build inputs), build (executable plus arguments), and optional route (deep link requested on launch). The tool never infers navigation or tries to restore private state. Add reload.json and .ios-reloaded/ to your ignore file.
- Provide a trusted local build wrapper. It receives SIMULATOR_UDID, must emit plain Swift compiler jobs and finish with `IOS_RELOADED_APP=/absolute/path/Your.app`. For the app target only use Debug, DEBUG, HOT_RELOAD, -Onone, -Xfrontend -enable-implicit-dynamic, -Xfrontend -enable-private-imports and DEFINES_MODULE=YES. Keep symbols exported. See Fixtures/build.sh. If a no-op build omits compiler jobs, the demo reuses matching metadata keyed to the worktree, compiler path and built images. For other wrappers, capture fresh jobs if start reports `patchable: false`. The wrapper owns cache and concurrency policies.
- Disable by launching normally, setting IOS_RELOADED_DISABLE=1 or creating ~/.ios-reloaded/disabled, or removing HOT_RELOAD. Mirror these checks in your wrapper. Stop before changing configuration. Always validate final code with a clean normal build.

## Toolchain checks

Hot reload is enabled by a capability probe, not by matching version numbers. On first use with a toolchain, start, probe and apply run a small probe with the selected Xcode. It generates a patch for a sample type with the same transformer a session uses. It compiles the sample with the hot compiler flags and the patch against it for the iOS Simulator, then signs and verifies the patch. It then builds the same sample as a macOS process with the same compiler, loads the signed patch into it and checks that the replacement runs. The probe takes a few seconds and needs no simulator.

Successful checks are cached in the private directory `~/.ios-reloaded/toolchains`, keyed by Xcode's build version and the compiler version from `swiftc --version`. If a check fails, the command reports the failed step and diagnostics. The next attempt retries automatically.

Run `ios-reloaded doctor` to refresh the shared result. A failed refresh clears the previous pass. MCP's `hot_doctor` runs the same check in temporary storage and leaves the cache untouched. Both skip the probe when hot reload is disabled or the toolchain override is set. Inspect `capabilityProbe` for the result, including the `simulator` stage if the SDK is missing. `testedToolchain` and `compatibleToolchain` describe the validated version pair and expected version family for information only.

To force hot reload without the probe, set `IOS_RELOADED_ALLOW_UNTESTED=1` for the session only. This override does not bypass the off switch or hot marker. The probe covers the compiler, linker, signing and Swift runtime. It does not cover a full Xcode build, the simulator loader or a running app, so rebuild the tool and loader and run `./verify` when changing Xcode. SwiftSyntax must load before the CLI can run, so rebuild from source if switching Xcode breaks startup.

## MCP

Launch the absolute CLI path with `mcp` over stdio in a trusted app checkout. CLI and MCP share the same handlers. Drop the `hot_` prefix for CLI verbs, using `update --check` for `hot_check_update`.

| Workflow | MCP tools |
| --- | --- |
| Inspect and configure | `hot_doctor`, `hot_discover`, `hot_setup`, `hot_init` |
| Run and edit | `hot_start`, `hot_probe`, `hot_apply`, `hot_stop` |
| Inspect session | `hot_status`, `hot_logs` |
| Reserve simulator | `hot_acquire`, `hot_release` |
| [Update the tool](#update-channels) | `hot_channel`, `hot_subscribe`, `hot_check_update`, `hot_update` |

`hot_setup` accepts optional simulator, project and scheme strings from discovery. `hot_init` requires a simulator UUID and writes a manual demo template. `hot_subscribe` requires a `channel` string. The others take no arguments. Use `hot_start` for a fresh build or `hot_acquire` for an exclusive turn. Probe compiles a pending edit without loading it or advancing the baseline. A `wouldRebuild` response skips the fallback build. The low-level probe with arbitrary diagnostic paths is CLI-only. Build operations can run project code and replace the installed simulator app. Diagnostics may contain paths and source.

For clients with a JSON server configuration and working directory support, adapt this example. Use a separate server process for each checkout.

```json
{
  "mcpServers": {
    "ios-reloaded": {
      "command": "/absolute/path/to/ios-reloaded",
      "args": ["mcp"],
      "cwd": "/absolute/path/to/app"
    }
  }
}
```

Call `hot_status` before editing. If `active` is false after a process exit, `hot_apply` can replay the saved patches. If `patchable` is false, inspect the start warning. After an apply, check the tier and inspect the running UI independently. A client without working directory support can launch a wrapper that changes directory and executes the CLI.

## Sharing a simulator

Choose a mode before launching. Use a single tool version across cooperating clients and stop older sessions before upgrading.

| Workflow | Begin | End | Ownership |
| --- | --- | --- | --- |
| Ordinary session | `start` | `stop` | One checkout until stopped. Agents there can share applies. |
| Testing turn | `acquire` | `release` | One agent in one checkout for five minutes, renewable. |

Configure each checkout independently with the same simulator UUID. Use a separate persistent MCP process per agent. Each gets its own identity unless you set `IOS_RELOADED_AGENT`. CLI turns need a unique, stable identifier for all commands in that turn. For example, in one shell in a trusted checkout with a configured app:

```sh
export IOS_RELOADED_AGENT="$(uuidgen)"
ios-reloaded acquire
# After successful acquisition, edit a view and check the result.
ios-reloaded apply
ios-reloaded status
# Finish taps, screenshots and any log collection before releasing.
ios-reloaded release
```

- A fresh acquire builds, installs and launches this checkout. Repeating it as the owner renews the turn without rebuilding. Successful applies also renew. The deadline runs from command completion. A held operation lock protects a running build even past expiry.
- Status reports `reservation` as `free`, `session`, `owned` or `busy` for a configured checkout. Timed reservations include remaining `turnSeconds`. On a retryable `busy` result, back off and retry. Acquisition is first available with no FIFO guarantee.
- Release stops the session and removes its baseline, patches and logs. It leaves the installed app running. The next checkout starts a fresh process. Expiry allows takeover without a background service. It does not run cleanup. Use `stop` in an abandoned checkout to clear its files.
- The lock coordinates this tool only. It cannot lock Device MCP, source editors, Xcode or other simulator clients. Share the simulator cooperatively. Separate checkouts isolate source edits. The same bundle ID can retain app data across installs. Use separate simulators when stored data or parallel UI interaction must be isolated.
- [Optional agent skill](skills/ios-reloaded/SKILL.md) covers the handoff protocol. The installer does not modify your agent configuration.

## Reload and restart

- `apply` patches supported edits in place. Adding or removing a child expression inside an existing body can work. Adding or removing a struct, stored property or Swift file requires a rebuild. Use `probe` first if preserving state matters.
- `start` requests an Xcode build and a fresh app process. Build caching can reduce the work. If the previous process has already exited, `apply` can relaunch the same installed hot build and replay saved patches after startup. Use `start` for changes that must run during initialization.
- Both fresh launches lose in-memory state. Persistent data can survive. There is no separate restart command.

## Behavior and limits

- The host stores one private session per checkout. Manual mode uses `.ios-reloaded`. Automatic mode uses a private per-checkout directory in macOS temporary storage. Automatic settings and matching compiler metadata survive stop. Repeat setup after temporary storage cleanup or changes to Xcode, project settings or installation paths. File locks serialize changes across CLI and MCP. The app watches its inbox, so on-demand applies need no background daemon or web server. Run stop before removing a worktree. Stop cleans the session and its logs. Unexpected exits can leave files until stop.
- The simulator loader receives a per-launch secret via the launch environment. It watches the app's temporary directory, validates the session-bound HMAC and SHA-256, stages the verified bytes, then loads the image and posts a main-thread notification. This trusts local users with process and workspace access. Loaded images persist until process exit.
- The session copies the app Swift module and source membership at build time. Third-party headers and dependencies still resolve from their original locations. The baseline advances after acknowledgement. The process can replay previous images after exit. Structural changes, multiple edited files, unavailable compiler jobs and rejected patches trigger a rebuild. Syntax errors leave the running app alone. An acknowledgement confirms code loading, not visual correctness. Unsupported Swift features and changes to opaque view types can still fail or crash. Rebuild with start if uncertain.
- Only the app module is patchable. List other build inputs in watch. Discovery lists containers and schemes. It does not infer complex dependency graphs, support physical devices, patch packages or guarantee that every view retains state. Keep normal builds available on untested toolchains.
- The simulator wrapper defaults to compilation caching. Cached builds were tested on the demo. Custom wrappers may emit different compiler logs. Test each installed stable and beta Xcode independently. Check an actual Release archive using `Fixtures/guard.sh path/to/Demo.xcarchive path/to/release.log`.

Apache-2.0. See LICENSE and NOTICE.
