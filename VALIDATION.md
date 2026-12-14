# Local validation

## 14 December 2026 · Xcode project formats and mixed schemes

On Xcode 27.1 (27A9269) and Apple Swift 6.4, `./verify` passed 37 XCTest cases, macOS runtime tests, simulator patch compilation and ordinary Debug and Release isolation checks. The local install contained five files. The new tests used a dedicated iOS 27.0 iPhone 17 simulator.

- A JSON `project.xcproj` with two synchronized source folders and two app entry points patched the selected app in place. The product was `Test Debug.app` and the module was `Test`. Changing the project file returned `wouldRebuild`.
- In a separate JSON project run with the installed CLI and a wrapper, two taps set a SwiftUI counter to 2. The simulator accessibility tree showed “Before”, “After” and “Before” across the edit and revert. The PID stayed the same and the counter remained at 2. Patch acknowledgements took 1,018 ms and 988 ms.
- A legacy project with a second app and a linked local Swift package ran through a pass-through wrapper from the checkout root. The app kept `DEBUG`. Only the selected app's compiler jobs had hot flags. Two starts were patchable. A view edit and revert kept the same PID. A package edit and revert each rebuilt, and a subsequent view edit patched the new process. Source and project hashes matched after the test.
- A separate variant built the sibling app for the watchOS simulator without hot flags. This tested compilation as a dependency. It did not test embedding, pairing, a watch launch, remote binary packages or sign-in.

All five simulator scripts passed. The three automatic setup scripts and shared-turn test used the installed CLI. The transport and recovery test used the development build.

### Xcode 27.2 (27B52) and Apple Swift 6.4.2

An external run of `./verify` on the original `33d4900` checkout reportedly passed in about 35 seconds. The updated version parser accepts this pair in unit tests. The new implementation still needs a build, installation and simulator trial on that toolchain.

## 14 December 2026 · Toolchain capability probe

On Xcode 27.2 (27B52) with Apple Swift 6.4.2, the capability probe passed in about 3 seconds through `doctor`, and the cached result was reused by later commands. Unit tests cover the cache key, reuse of a cached result, the failure message and a live probe with the selected toolchain. A probe failure was not reproduced on a real toolchain.

On Xcode 27.1 (27A9269) with Apple Swift 6.4, all 45 tests passed after the cache and diagnostic fixes. With verbose Xcode diagnostics enabled, `doctor` passed. A file size limit forced the host compilation to fail in a second checkout. The MCP check left the first checkout's cached pass unchanged. A failed CLI refresh cleared it, and a normal retry succeeded. Unit tests simulated a missing SDK and checked rejection of a non-private cache directory and a symlinked record.

## 14 December 2026 · Swift 6 simulator trial

On Xcode 27.1 with Swift 6.4 and an iOS 27.0 iPhone 17 simulator, a disposable SwiftUI demo in Swift 6 mode with MainActor default isolation ran for 6 hours and 24 minutes. All 77 headline edits and the final revert patched the original process. The simulator accessibility tree showed each expected headline and the counter stayed at 2. Median acknowledgement was 984 ms, excluding rendering. This was a single-target demo.

All 31 XCTest cases passed in each of six hourly runs and the final verification. Automatic integration, manual recovery, shared simulator turns and the unsigned Release archive guard passed. A separate check confirmed that changing Xcode's output directories now leaves the running app alone until setup is repeated.

## 12 December 2026 · Checkout move and recovery

The copied Swift module cache still referenced the previous checkout. Moving the old `.build` directory aside allowed a clean build. On Xcode 27.1, `./verify` passed all 30 XCTest cases, host runtime checks, patch compilation and build isolation checks. The unsigned generic iOS Release archive passed `Fixtures/guard.sh`. A temporary installation in a path containing spaces resolved its loader through a symlinked CLI.

On the dedicated iOS 27.0 simulator, `Tests/Simulator/run.sh` passed patching, replay, structural rebuild and loader timeout recovery. After installing an ordinary Debug app, the test marked the old session as interrupted. Apply refused recovery and the installed executable still matched the ordinary build. Automatic fallback now checks the installed path and hot marker before building and again before replacing the app. External installers do not share the tool's lock, so the final check and install are separate operations.

Both automatic integration and the two-checkout simulator handoff passed. A separate run with the installed CLI captured the headline changing from “Hello, SwiftUI” to “Automatic” and back in the same process. Patch and revert acknowledgements took 998 and 1,006 ms. The counter stayed at zero, so this run did not test retention of a user-modified value.

## 11 December 2026 · Original validation

Apple Silicon, Xcode 27.1 (27A9269), Apple Swift 6.4, iOS Simulator SDK 27.1 and iOS 27.0 runtime. One dedicated simulator. The demo is a single app module with no third-party dependencies.

The package suite passed 30 XCTest cases. Simulator observations below span the original end-to-end tests and the subsequent shared-turn work.

## Automatic SwiftUI mode

A disposable Demo copy had its hook, per-view reload code and hot build settings removed. Discovery selected the app, scheme and one booted simulator. File hashes matched before setup and after reverting the edits. Ordinary Xcode Debug output after a hot build had no exported hot marker in the executable or debug library.

- On screen, a headline patch preserved a count of 2. A button action patched over MCP increased it to 4. Reverting preserved 4. A separate @State test preserved 1. Four small patches took 0.95–0.99 seconds each.
- Inserting an inline Text child took 2.94 seconds. Removing it took 0.97 seconds and preserved 1 in the same process. Adding a new View declaration in the same file reported wouldRebuild on probe. Applying and reverting it took 5.97 and 5.07 seconds with fresh processes.
- Run `Tests/Simulator/automatic.sh UDID` after `./verify` on a dedicated booted simulator. It replaces dev.iosreloaded.Discovery. An optional second argument supplies an absolute installed CLI path. The script checks a nested project, two starts, a dry run, a patch, a revert and checkout file hashes. The visual checks above were separate.

These are individual demo observations. They do not establish a speedup for a production app.

## Parallel agents

Two disposable fixture checkouts with different source edits raced for one simulator UUID. One CLI won. The other received a retryable busy response. A different identity in the winning checkout could neither apply, start, acquire, release nor stop its session. Renewing the lease preserved the running process through a patch. After release, an MCP client in the second checkout launched a different process with zero inherited patches. The test passed with a development executable and with an installed CLI in a path containing spaces. The installer test used a temporary prefix and no global configuration.

Expiry and abandoned leases were tested with a controlled clock and temporary directories. The simulator test used real processes and isolated checkout directories. It did not exercise Git branch operations, shared app data isolation or third-party UI automation locks. Run `Tests/Simulator/turns.sh YOUR_SIMULATOR_UDID` to repeat it.

## External reinstall

The smoke test installed an ordinary Debug build over the hot app. Apply refused the changed install. Stop removed the previous session and the test verified that its inbox was absent in the current data container. A separate unit test confirms that cleanup leaves mismatched session IDs and PIDs untouched.

## What was observed

| Check | Result |
| --- | --- |
| SwiftUI | After two taps, changing the headline kept 2. A second edit over MCP changed the button to add two. The next tap produced 4. Reverting the edit kept 4. |
| UIKit | The visible controller kept its count of 2 through a label change and revert. The SwiftUI tab still showed 4 on return. |
| View hierarchy | Replacing a Text with an HStack containing an Image and Text rendered the new hierarchy and kept 4. |
| Observable model | A temporary fixture variant using a private @StateObject with an @Published count retained 1 through a body edit. Termination and replay restored the code with the count reset to 0. |
| Cached builds | Real SwiftDriver jobs contained -cache-compile-job. Returning to the original fixture recorded three cache hits. A second start reused matching metadata on a no-op build. The exported marker passed the CLI check. |
| Recovery | Syntax and type errors left the running process intact. Corrected code patched the same process. A stored property change rebuilt. A stopped process relaunched with replay. |
| Loader failure | Disabling the loader at launch produced a readiness timeout and inactive session. A later start succeeded. Disabling the inbox during a live session caused a timeout and automatic rebuild in 17 seconds in one run. |
| Build isolation | A clean Xcode Debug build completed without hot compiler options. An unsigned generic iOS Release archive passed the fixture guard. Direct Swift compiler builds also passed the guard and its hot negative control. |

UI observations used the simulator screen and taps. The CLI and stdio MCP tests ran through real sessions. No patch bytes were moved by hand. The visual experiments and automated checks took place across several revisions during local development.

## Timing sample

After starting a hot build and then running a clean ordinary Debug build against the same Xcode project, 11 successive headline edits and one revert all patched the same process. The frozen module remained usable. There were **zero fallbacks in 12 eligible edits**. The first apply took 2,796 ms. The next 11 took 964–988 ms with a median of 973 ms. The CLI measures dispatch through acknowledgement, excluding process startup and screen rendering. RSS sampled by ps rose from 340,752 KiB to 342,240 KiB, about 1.45 MiB. These figures describe one short series. Loaded images remain resident. Restart periodically on long sessions.

A separate smoke rerun recorded five patches ranging from 1.48 to 6.54 seconds. Some of this run overlapped a fresh package build. The deliberately disabled inbox required 20.04 seconds for timeout and recovery in that run. Treat the short timing series as a baseline for comparison, not a latency guarantee.

## Reproduce

1. Run `./verify` for package tests, macOS runtime and tamper checks, simulator patch compilation, signing and direct build isolation.
2. Run [the automated simulator test](Fixtures/README.md#automated-simulator-smoke-test) and the manual counter checks on the same dedicated simulator.
3. Follow [the archive procedure](Distribution/Installation.md#verification-before-tagging). Keep compiler logs local.

## Review boundaries

- Verify beta toolchains, hosted CI, Homebrew installation, Xcode Previews and individual agent clients independently. Stdio testing used a local JSON-RPC client.
- Recheck consumer-specific wrappers, macro plugins, module dependencies, navigation restoration and long-running memory use. The demo cannot establish a general fallback rate.
- Use a normal build to verify final edits. The app owns state and redraw participation. A replay can restore code across launches. In-memory state belongs to the old process.
- Session locks support explicit applies without an always-running daemon. There is no background collection when a worktree is deleted. Stop before deleting it. A process killed mid-operation may leave temporary files.
