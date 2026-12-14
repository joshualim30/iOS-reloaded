# Demo fixture

The Demo scheme targets iOS 17 or newer. Its two tabs use independent counters. Each screen opts in to refresh in its own source file. The fixture links no loader library.

## Check a running session

Start the fixture using the repository's session instructions. Use the same simulator for each step.

1. Open the SwiftUI tab and tap **Add one** three times. In `Demo/App/ScoreView.swift`, change only the text “Hello, SwiftUI” and apply. The new headline should appear with a count of 3 and the same process ID.
2. Apply a second headline edit, then revert it and apply again. The count should still be 3.
3. Open the UIKit tab, increment twice and edit “Hello, UIKit” inside `DemoController.refresh()` in `Demo/App/UIKitScreen.swift`. Apply and check that the visible label changes with a count of 2.
4. Introduce a temporary syntax error. An unsuccessful build should leave the old application running. Undo the error before the next step.
5. Add a stored property with a default value to `ScoreView`. Expect a rebuild. Set the route to `reloaded-demo://counter` or `reloaded-demo://uikit` to check the requested tab after relaunch. Each tab's in-memory count can reset after relaunch.

A loader receipt confirms that the patch was loaded. Check the actual screen separately to confirm redraw and state retention.

## Build modes

From the repository root, run `Fixtures/build.sh hot "$SIMULATOR_UDID"` for a hot-enabled Debug build. Choose `normal` for plain Debug and `release` for optimized builds. With no UDID, the wrapper targets a generic iOS Simulator destination. The wrapper defaults to compilation caching. Set `COMPILATION_CACHE_ENABLE_CACHING=NO` for a comparison run.

For compiler-only validation, `Fixtures/compile.sh OUTPUT_DIRECTORY hot` invokes the simulator Swift compiler directly. It does not exercise the Xcode build service, Xcode compilation cache or a running simulator.

## Release guard

Supply a fresh Release compiler log or corresponding build settings. A stripped binary alone cannot prove which flags were used. The guard checks the executable, linked libraries, embedded artifacts and build settings. It treats all dynamically replaceable fixture symbols as unexpected.

```bash
set -e
out=$(mktemp -d)
Fixtures/compile.sh "$out" release >"$out/release.log" 2>&1
Fixtures/guard.sh "$out/Demo.app" "$out/release.log"
```

For an Xcode archive, pass the `.xcarchive` directory and its Release log instead.

## Automated simulator smoke test

Run `./verify`, then `Tests/Simulator/run.sh YOUR_SIMULATOR_UDID` with a dedicated, booted simulator and no other session on it. This installs and terminates the demo. It uses a disposable copy of the fixture and the default Xcode DerivedData location. The test exercises a second start, CLI and MCP edits, a revert, UIKit, syntax and compiler failures, process termination, replay, structural rebuild and a disabled inbox. The last case intentionally waits for the acknowledgement timeout. It checks transport and process identity. Use the manual steps above to inspect the screen.

## Automatic setup tests

Use one dedicated simulator and run the scripts sequentially after `./verify`. Each accepts a UDID and an optional absolute CLI path.

- `Tests/Simulator/automatic.sh` checks standalone setup, MCP and changed build paths.
- `Tests/Simulator/xcproj.sh` requires iOS 18+ and checks a JSON project, separate app entry points, a custom product name and project-file changes.
- `Tests/Simulator/scoped.sh` uses a pass-through build wrapper, a second app and a local Swift package. It checks compiler flags, repeated starts, same-process patches, package rebuilds and subsequent patches.

## Two agents on one simulator

After `./verify`, run `Tests/Simulator/turns.sh YOUR_SIMULATOR_UDID` on a dedicated, booted simulator with no active session. To test an installation, set `IOS_RELOADED_CLI` to the absolute path of its executable. The installed variant has to locate its own loader.

The script races two disposable copies of the demo with separate source edits and one bundle ID. It asserts exactly one winner, rejects mutations by another agent, renews and patches in the same process, then releases. A second client starts via MCP and checks for a different process with zero inherited patches. Neither test uses Git metadata. The demo can remain installed and running after release.
