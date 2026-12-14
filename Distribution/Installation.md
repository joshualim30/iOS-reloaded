# Local installation and release checks

Use a Mac with full Xcode selected and its iOS Simulator SDK installed. The CLI links against SwiftSyntax and SwiftParser in that specific Xcode installation. Build locally again after changing toolchains. Keep the old Xcode available until you stop any open sessions.

## Install from source

Run these commands in the checkout. Choose a private, writable prefix. The installer replaces the files listed below on subsequent installs. It requires neither administrator access nor changes to your shell profile.

```sh
prefix="$HOME/.local/ios-reloaded"
./install.sh "$prefix"
export PATH="$prefix/bin:$PATH"
ios-reloaded doctor
```

The installer builds the host CLI in Release mode and signs the Simulator loader locally. Hot reload still requires a separate Debug build of the consuming app. The prefix contains only these files.

- `bin/ios-reloaded` is also the executable for MCP clients.
- `share/ios-reloaded/Loader.dylib` is for injection at launch. Keep it outside the app target.
- `share/ios-reloaded/ReloadHook.swift` is the optional source to copy into the app.
- `share/ios-reloaded/LICENSE` and `share/ios-reloaded/NOTICE` accompany the tool.
- `share/ios-reloaded/REVISION` records the clean Git commit or `unversioned` for a modified checkout or source archive.

For a SwiftUI project with a scheme that selects one iOS Simulator app, boot the intended simulator and run `ios-reloaded setup` in a trusted checkout. Verify the reported bundle and simulator, then run `ios-reloaded start`. See [automatic setup](../README.md#automatic-swiftui-setup) for limitations. No hook file or project edits are required for this mode.

For manual integration in your app's worktree, run `ios-reloaded init YOUR_SIMULATOR_UDID`. The generated file is an example for the demo. Replace its target, paths and build command as described in [Connect an app](../README.md#connect-an-app). The installed CLI sets the absolute loader path and prints the hook location automatically. Development binaries default to `.build/Loader.dylib`. Existing configurations are never overwritten. If you move an installation, stop sessions first and update the loader path in each configuration.

Use the absolute CLI path with the argument `mcp` and set the working directory to the configured app worktree. For a local install under a path containing spaces, pass the path as one argument. Avoid colons in the loader path because the dynamic loader uses them to separate libraries.

To uninstall, stop each session from its own worktree and quit its simulator app. Remove the six installed files above and any PATH entry you added. Remove the hook and its call sites from each app if retiring the integration. You can also remove `~/.ios-reloaded/updates` to forget your subscription.

## Updating

For an older installation, run `./install.sh "$prefix"` once from a checkout containing the updater. Choose an [update channel](../README.md#update-channels). The CLI and MCP store that choice in `~/.ios-reloaded/updates/channel`. They never poll in the background. The choice applies to all installations for that user. Only the installation running the update is replaced.

Run `ios-reloaded update --check` to compare the installed revision with the selected GitHub branch. If the installed revision is unknown or unversioned, `updateAvailable` is `null`. A source build under `.build` can check for updates. To install one, use the CLI installed by `install.sh` in a writable prefix.

Stop sessions across all checkouts first. The updater can detect an active session only in the current checkout. Run `ios-reloaded update` to fetch the branch again and run its build scripts locally. This trusts the current branch tip, which may have changed since your last check. The updater aborts if the branch moves during download. A matching installed revision skips the build.

The updater stages the CLI and loader together, checks the revision, loader signature and CLI, then replaces the six files above. The selected branch must include an installer that writes the matching `REVISION`. Older installers fail this check and leave the live files alone. The updater attempts to roll back failed file replacements. The whole set cannot be swapped atomically across a power loss. If interrupted, rerun `./install.sh "$prefix"` from a trusted checkout. Restart every MCP server using that installation after a change. App sources and any copies of the optional hook stay as they were.

## Verification before tagging

Run `./verify` with each supported Xcode and follow the [fixture checks](../Fixtures/README.md) on a dedicated simulator. Use the following commands to check an unsigned Release archive without connecting to a device.

```bash
set -eo pipefail
out=$(mktemp -d)
xcrun xcodebuild -project Fixtures/Demo/Demo.xcodeproj -scheme Demo \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$out/Demo.xcarchive" CODE_SIGNING_ALLOWED=NO archive \
  2>&1 | tee "$out/release.log"
Fixtures/guard.sh "$out/Demo.xcarchive" "$out/release.log"
```

Record the compiler and SDK versions. Review tracked files and staged changes for local paths, credentials, session snapshots, generated apps and logs. Include LICENSE and NOTICE in every source archive. This project uses toolchain libraries in place. Keep Xcode and its libraries out of distribution artifacts.

The [workflow](../.github/workflows/verify.yml) runs on pull requests, tag pushes and manual dispatches. A new commit to a PR cancels its superseded run. Branch pushes skip CI because changes to the four protected branches already require a passing PR check.

The stable job uses the runner's default Xcode. The beta job looks for an Xcode beta by application name. Each runs compiler tests, macOS runtime tests, Release archive isolation checks and a local installation smoke test. Tag pushes and pull requests report a warning and skip beta testing when no beta is installed. A manual dispatch fails in that case so a release reviewer can distinguish missing coverage. Check the logged versions. Neither job boots a simulator, publishes packages or proves live redraw.

## Future Homebrew tap

`ios-reloaded.rb.in` is an unpublished source formula template. For a future release, substitute the public homepage, versioned source tarball URL and the SHA-256 of that exact archive. Place the result in a local tap as `Formula/ios-reloaded.rb`. Test a source build and run `brew test` and `brew audit` against the tap's formula before publishing. Avoid prebuilt bottles because the SwiftSyntax runtime path is specific to the build machine's Xcode.
