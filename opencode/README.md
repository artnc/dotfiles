# OpenCode

`install.sh` symlinks the shared `opencode.json` and a hostname-selected work or personal profile as `opencode.jsonc`.

CLI preferences need different handling because OpenCode replaces `cli.json` atomically, which breaks a file symlink. The installer merges this repo's `cli.json` into the live file. The local `settings-sync` TUI plugin syncs fields changed in the UI back into this repo, preserving unrelated repo edits without copying runtime or credential files.

Run `./install.sh` after editing the tracked CLI settings. Restart the TUI after adding the sync plugin so that it starts watching saves. Run `make -C opencode test` from the repo root to test the plugins.

Run `make -C opencode test-native` for native footer (`2.2.2`) and transcript (`2.4.3`) compatibility tests. Setup downloads checksum-verified OpenCode source and exact renderer dependencies into `/tmp`. Passing runs delete their workspace but keep the shared npm cache. The tests render native components for prompt status, goals, `/btw`, metadata, activity groups, notices, and turn footers. Backend state, theme providers, dialog hosting, and decorative animation use test adapters. No real prompts, goals, or worktrees are created.

The `hide-activity-summary` TUI plugin hides tool-count summaries, `Moved to` and `Instructions updated` notices, and agent/model/timing footers. It also trims decorative viewport padding, standalone prompt hints, and duplicate prompt metadata. It leaves permission controls, errors, retries, interrupted turn footers, expanded tool details, and running status labels visible.

The `prompt-footer` plugin only adds model, reasoning-variant, and connected-MCP controls through `prompt.footer`. Click the model or effort to open its native selector, or the MCP count to toggle the right sidebar. The count follows the current workspace and excludes disabled, failed, pending, and unauthenticated servers. The bundled footer stays enabled, and `prompt.footer.status` is never replaced. Native OpenCode owns the location menu, `/goal`, `/btw`, worktree progress, subagent/shell activity, shell-mode exit hint, and context/cost formatting. Operational hints and unrecognized UI remain visible. Supplemental controls yield to native UI in shell mode and below 100 columns. The native full path and token count are intentionally retained until finer-grained customization hooks exist. Prompt trimming still keeps the model row when it shows auto-accept mode or a usage limit.

The `half-cell-padding` plugin paints a `▄` top edge on the input and matching `▄`/`▀` edges on previous user turns. Native padding, text, hit targets, and scroll anchors stay unchanged. Disabling the plugin restores the original paint hooks.

Local plugins stay enabled across upgrades. They match known UI structures rather than checking the OpenCode version. The native test versions are fixtures, not runtime requirements.
