# Changelog

What changed in each release of the Herd console, newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow
[Semantic Versioning](https://semver.org/). User-visible changes go under **Unreleased**
in the same commit; see [AGENTS.md](AGENTS.md#releases).

## [Unreleased]

### Added

- Interactive **Herd** status-bar popover (`plugin.herd.toggle_popup`): clicking the Herd widget toggles a floating popup showing live terminal/agent status counts, **All** / **Attention** / **Idle** filters, **Watch**, confirmed **Stop** (rechecked for `working`/`blocked` terminals without `--force`), **Refresh**, **Start**, and **Console** controls, falling back to **Open herd console** on older Tern versions.
- Live inline search (`/`) filtering terminals by name, address, agent, status, worktree, machine, and parent while retaining ancestor rows in tree mode.
- Collapsible tree branches (`Space`, `Left`, `Right`) with collapsed descendant counts (`+N`), sort mode cycling (`S`: Tree, Urgency, Turns, Name), clipboard copy (`c` address, `C` worktree, and Copy logs), jump to parent (`P`), and per-row right-click context menus.
- Extended `hc` control plane: quick-unblock **Send keys…** (`e`), confirmed **Kill…** (`K`), finished terminal **Remove** and confirmed **Prune finished…** (`R`), terminal **Label…** editing (`L`), **Start agent…** discovery of `hc templates` plus Shell and Custom command, **Start agent here…** in the selected local worktree (`N`), and **Live-tail logs** (`t`, 1.5 s refresh) with `40`/`120`/`300` line depth cycling.
- Native Tern 0.9.45 integrations: dedicated **Herd** status-bar widget (`text`, `ring`, `bar`, `graph`) with an interactive hover card (`Watch` and `Stop` buttons), aggregate tab status reporting (`BlockCx:status`), instant Watch float/dock sync on `float_moved`, blue-tinted Watch tabs, **Tile Herd Watch viewers** (`plugin.herd.tile_watchers`), a **Start Herd agent in this folder** Files pane button, and Carly integration (`tern.carly.context`, `summary` and `open` exports, and **Ask Carly** for blocked/errored terminals).
- Cross-platform static Luau type-checking in `test/typecheck.sh` supporting Linux (`x86_64`, `arm64`), macOS, and Windows (`x64`) pinned to Tern 0.9.45 declarations.
- Windows support: `USERPROFILE` home resolution, `%LOCALAPPDATA%\Programs\herdr-core\hc.exe` discovery, UNC path recognition, case-insensitive `~` folding, backslash path splitting, Windows argument quoting, normalized `.exe` agent icons, and local artifact discovery via `tern.fs` and PowerShell `LastWriteTimeUtc`.
- Agent icons for Antigravity (`antigravity`, `agy`), OpenCode (`opencode`), Gemini CLI (`gemini`), and Windows shells (`powershell`, `pwsh`, `cmd`).
- Filter tab counts on **All**, **Working**, and **Done** alongside **Needs you**, and a 2×2 compact stats grid on ultra-narrow (< 48 columns) splits.

### Changed

- **Previous Herd terminal that needs you** now binds **Ctrl+Alt+Shift+Y** (⌘⌥⇧Y on macOS) instead of **Ctrl+Alt+Shift+U** to avoid colliding with Tern's default keymap preset.
- **Float Watch** (`p`) and **Dock Watch** (`d`) keep keyboard focus on the Herd console, and dismissing **Send**, **Send keys**, **Interrupt**, **Kill**, **Prune finished**, **Label**, **Start agent**, or **Run scope** dialogs restores focus to the console.
- Refined table card styling, search bar and live-tail highlights, selected-row contrast and 3px leading accent stripe in light and dark themes, leading cell indentation, and responsive Logs card header wrapping on narrow panes.

### Fixed

- Deferred `hc_path` caching until an `hc` invocation succeeds or returns a valid `hc` JSON error, allowing automatic fallback across candidate paths while keeping harness pins first.
- Queued follow-up `hc get` detail fetches and `hc ls` refreshes when cursor movement, scope switches, `start_agent`, or manual refresh (`r`) overlap an in-flight request; manual `r` now force-refreshes details and artifacts.
- Fixed Activity inbox `Esc` to cancel an armed clear confirmation before closing the inbox, allowed `n` (`Start agent…`) while the inbox is open, ensured `spawn_error` paths re-render, fixed UTF-8 middle truncation for worktree leaves, cancelled request expiry timers on retire/scope switch, and eliminated redundant idle-poll re-renders.

## [0.3.0] - 2026-11-05

### Added

- Run picker in the console and palette switches between All terminals and remembered run scopes without reopening the console.
- Next/previous needs-you commands and global shortcuts focus the console and cycle blocked or errored terminals without attaching.
- Activity inbox shows observed terminal updates with unread badges and Mark read/Clear controls, including finishes while finished rows are hidden.
- Static Luau type-check in CI and locally with `test/typecheck.sh` checks every plugin module.
- Watch reuses its read-only viewer; Float Watch (`p`), Dock Watch (`d`) and Park Watch (`z`) arrange it without stopping the terminal. Writable Attach stays separate.
- Report, Review and Brief buttons on the selected card open those files from the terminal’s worktree in Tern; the paths are configurable (palette: Configure Herd artifacts). Local terminals only; needs GNU find.

### Changed

- Minimum Tern version is now 0.9.12, whose native host identity and viewer
  layout APIs are verified for viewer reuse and float/dock/park.
- Selected-card artifact links now appear only for existing local files, and
  viewer controls reflect whether Watch is tiled, floating or parked. Inapplicable
  layout keys explain why in the dock; writable Attach panes remain separate.
- Unknown models show `—`; status ages explicitly distinguish hc timestamps,
  changes seen by Herd and unknown ages.
- Viewer controls and notices stay with their owning window replica instead of
  being overwritten by unrelated clients; ownership recovers after reload or a lost reporter.

## [0.2.2] - 2026-11-05

### Fixed

- Watching a terminal by double-click or keyboard no longer also opens a system browser
  or duplicates the action when another Tern client is attached.
- Console action discovery backs off to twice per second while the console is unfocused,
  without delaying actions when focus returns or a background consumer has a pending request.

## [0.2.1] - 2026-11-05

First public release.

### Added

- A Tern block showing herdr-core terminals and coding agents as a parent–child tree, with
  status, turn counters, worktrees and machine warnings.
- All, Needs you, Working and Done filters; subtree focus and a switch to show finished terminals.
- A selected-terminal card with model, status age, parent, worktree and exit details, plus
  an on-demand card for the last 40 lines of output.
- Read-only watch and writable attach splits, confirmed send and interrupt actions, and a
  shortcut to open a local worktree in Tern's git block.
- Transition toasts, a mute switch and a status-line summary of working, blocked and errored agents.
- Responsive layouts for wide and narrow panes, keyboard navigation and saved view settings.
- Stale-data handling that keeps the last good terminal list visible when `hc` fails.
- An isolated headless screenshot harness with a fake `hc` and fictional fixtures for normal,
  empty, error, deep-tree, transition, degraded and remote-machine states.

[Unreleased]: https://github.com/DarkoKuzmanovic/tern-herd/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/DarkoKuzmanovic/tern-herd/compare/v0.2.2...v0.3.0
[0.2.2]: https://github.com/DarkoKuzmanovic/tern-herd/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/DarkoKuzmanovic/tern-herd/releases/tag/v0.2.1
