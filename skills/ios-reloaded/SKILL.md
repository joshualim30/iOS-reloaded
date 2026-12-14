---
name: ios-reloaded
description: Apply and verify SwiftUI or UIKit edits with iOS-reloaded in a configured Debug simulator worktree, including shared simulator turns across agents.
---

From the tool checkout, `./install.sh "$HOME/.local/ios-reloaded"` installs the CLI at `$HOME/.local/ios-reloaded/bin/ios-reloaded`. Register a stdio MCP server in the client with that expanded absolute path as the command, `["mcp"]` as its arguments and the trusted app checkout root as its working directory. If a build wrapper is required, set `IOS_RELOADED_XCODEBUILD` to its absolute path in the server environment before discovery. Restart the server and check `hot_doctor` and `hot_status`.

Run from the trusted app checkout. Use hot_discover and hot_setup for a scheme with one iOS Simulator SwiftUI app, or inspect the existing manual reload.json and wrapper. Confirm the bundle and simulator UUID before launch. Use hot_probe for a compile check without loading or rebuilding. Use the same UUID for any separately authorized UI tools. Acquiring or applying may run the wrapper and replace the installed app.

- Use one stdio MCP process per agent and checkout. For CLI turns set `IOS_RELOADED_AGENT` to a unique value and reuse it across commands for that turn. CLI verbs drop the `hot_` prefix, with `update --check` for `hot_check_update`.
- Use `hot_channel` for local update status and `hot_check_update` to check GitHub. Only change the shared subscription or install on request. `hot_subscribe` takes a `channel` of `release` (production, default), `beta` (staging) or `dev` (development). It saves the choice without installing. Before `hot_update`, make sure sessions across checkouts have stopped. It builds upstream code and replaces the installed tool. Restart MCP servers when `restartRequired` is true.
- Check `hot_status`. For an ordinary `session` use `hot_apply` only if sharing that session is intended. For independent work use a separate checkout. Apply includes all watched edits on disk, regardless of author.
- For a shared simulator call `hot_acquire` just before testing. A new turn builds and launches. On `busy`, do independent work or retry with backoff. Never stop someone else's session to claim a turn.
- Keep the turn through UI inspection. Repeat acquire before the five-minute deadline to renew. A fresh build after expiry invalidates earlier screen assumptions. If ownership is uncertain, check for `owned` before touching the simulator. External UI tools do not enforce turns.
- After `hot_apply`, check the tier. For `patched`, verify the visible change and any state expected to survive. For `rebuilt` or `relaunched`, restore the test scenario. On failure inspect diagnostics and correct the edit.
- Capture needed evidence and call `hot_release` in cleanup for your own turn, including on failure. It deletes the session and logs. Leave unrelated sessions alone. Use the project's ordinary build for final verification.
