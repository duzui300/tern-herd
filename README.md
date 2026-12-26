# Herd console for Tern (personal adaptation)

Watch and steer [herdr-core](https://herdr.dev) terminals and coding agents from a [Tern](https://stencil.so) block.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Typecheck](https://github.com/duzui300/tern-herd/actions/workflows/typecheck.yml/badge.svg)](https://github.com/duzui300/tern-herd/actions/workflows/typecheck.yml)

**Personal adaptation of [DarkoKuzmanovic/tern-herd](https://github.com/DarkoKuzmanovic/tern-herd).** Unofficial and not affiliated with Stencil (Tern) or herdr.dev. This fork adds first-class Windows support, Tern 0.9.45 native integrations (status widget, block status, Files pane launcher, Watch tiling, Carly context and exports), inline search, tree folding, sorting, right-click row menus, live-tail logs, and full `hc 0.1.18` terminal lifecycle controls.

## What it adds

- A parent-child tree of terminals with agent icon, status, turn counter, worktree, collapsible branches (`Space`/`Left`/`Right`), and sort cycling (`Tree`, `Urgency`, `Turns`, `Name`).
- **All**, **Needs you**, **Working**, and **Done** filter tabs with live counts, inline search (`/`), subtree focus (`f`), and finished terminal visibility (`h`).
- A run scope picker with remembered labels so you can switch scopes without reopening the console.
- Next and previous needs-you navigation from any tab, with console focus and no automatic attach.
- An Activity inbox with shared unread badges, observed transition history, and scope-aware Mark read/Clear controls.
- A selected-terminal card with model, status age, parent, worktree, labels, exit details, clipboard copy (`c`/`C`), and right-click row context menus.
- On-demand and live-tail logs (`l`/`t`) with `40`/`120`/`300` line depth cycling and one-click Copy.
- Full `hc 0.1.18` control plane: start agents from resolved CLIs, `hc templates`, Shell, or custom commands (`n` or `N` in the selected worktree), send prompts (`s`), send quick-unblock keys (`e`), edit labels (`L`), interrupt (`x`), kill (`K`), remove finished terminals (`R`), and prune finished rows in scope.
- Reused read-only Watch viewers (full-width tinted tabs for agents, right splits for plain terminals), instant `float_moved` sync, explicit float/dock/park controls, **Tile Herd Watch viewers** (`plugin.herd.tile_watchers`), and separate writable Attach panes.
- Configurable local Report, Review, and Brief links opened as native Tern documents; Review selects the newest file by modification time on Linux and Windows.
- Native Tern 0.9.45+ integrations: dedicated **Herd** status-bar widget (`text`, `ring`, `bar`, `graph`) with an interactive hover card (`Watch` and `Stop` buttons) and a click-to-toggle floating status-bar popover (`plugin.herd.toggle_popup` on Tern 1.0+ with `All`/`Attention`/`Idle` filters, `Watch`, confirmed `Stop`, `Refresh`, `Start`, and `Console`), aggregate tab status via `BlockCx:status`, a **Start Herd agent in this folder** button in the Files pane, Carly context/exports (`summary`, `open`), and **Ask Carly** for blocked or errored terminals.
- Transition toasts, a mute switch, legacy plugin status segment support, responsive narrow layouts, remote-machine warnings, and stale-list retention when `hc` stops answering.

See [the plugin guide](plugins/herd/README.md) for full behavior and limits, and [CHANGELOG.md](CHANGELOG.md) for changes.

## Screenshots

These show made-up data from the isolated test harness, never a real work session.

![Herd console with a shop lead, builder tree and selected-terminal details](docs/screenshots/demo.png)

<p>
  <img src="docs/screenshots/narrow.png" alt="Narrow Herd console with wrapped controls and the details card below the terminal list" width="236">
  <img src="docs/screenshots/needs-you.png" alt="Needs you filter showing blocked settings and mobile builders" width="620">
</p>

![Logs card showing a fictional lead's recent output](docs/screenshots/logs.png)

![Fictional terminal transitions with completed builders, a hidden finish and unread activity](docs/screenshots/transition.png)

![Deep terminal tree with nested leads, many workers and a scrolling table](docs/screenshots/deep.png)

![Activity inbox with unread blocked, completed and finished-terminal updates and Mark read/Clear controls](docs/screenshots/activity.png)

![Selected local terminal card with Report, Review and Brief buttons for fictional worktree files](docs/screenshots/artifacts.png)

## Requirements

- **Tern 0.9.45 or later** (tested on 0.9.45 on Windows; Tern 0.9.12 core APIs remain compatible where optional features like `tern.chrome.widget`, `tern.files.button`, and `tern.carly` are guarded). Tern is closed beta and requires a Stencil account.
- **herdr-core `hc` 0.1.18 or later**, available from [herdr.dev](https://herdr.dev). The Herdr desktop app is not required.
- Windows and Linux are supported. **macOS is untested**; use ⌘⌥⇧H to open and ⌘⌥⇧J / ⌘⌥⇧Y for next and previous needs-you.
- For static type-checking: Bash (Git Bash on Windows works out of the box), `curl`, and `unzip` (or PowerShell `Expand-Archive` on Windows). For Linux headless screenshots: Bash, Git, `jq`, GNU command-line tools, and a working Tern graphics environment. `shellcheck` is optional.

## Install

Install directly from GitHub:

```sh
tern plugin install github.com/duzui300/tern-herd/plugins/herd
```

To work from a checkout instead, clone this repository and enter its root, then:

```sh
tern plugin link plugins/herd
tern plugin list --json
```

Expect Herd `0.6.0`, `status: "ready"`, and `problems: []`. Linking uses the files in place; each save hot-reloads the live plugin. After updating the checkout:

```sh
tern plugin reload herd
```

## Open and use

Choose **Open herd console** from Tern's palette, press **Ctrl+Alt+Shift+H**, or run this from a shell in the Tern window:

```sh
tern ctl plugins run plugin.herd.open
```

It focuses an existing Herd block in the current session or opens one beside the current pane. Agents remain owned by herdr-core: closing or parking a viewer does not stop them. Watch focuses its existing read-only viewer, unparking it if needed; Attach always opens a separate writable split. Viewer buttons match that read-only pane: tiled shows **Float Watch** / **Park Watch**, floating shows **Dock Watch** / **Park Watch**, and absent or parked shows neither. Keys still dispatch when a button is hidden; an inapplicable action gives a dock notice.
Viewer feedback belongs to one window replica at a time, so an unrelated
replica cannot erase those controls. If its reporter disappears, the bounded
lease expires and another capable replica can take over.

Choose **Next Herd terminal that needs you** / **Previous Herd terminal that needs you**
in the palette, or press **Ctrl+Alt+Shift+J** / **Ctrl+Alt+Shift+Y** from any tab.
These focus (or unpark/open) the current session's console and cycle blocked/errored
terminals in its saved run scope, wrapping in full tree order. They only select:
no watch, attach or send happens automatically. With multiple consoles, the focused
one wins, then the most recently focused/used, then the lowest pane id.

The selected card's **Report**, **Review** and **Brief** buttons open existing
local files beside the console; missing or remote files have no buttons.
Choose **Configure Herd artifacts**
(`plugin.herd.artifacts`) to edit global relative-path specs without opening a
console; `[]` disables the links. Defaults are `.scratch/report.md`,
`.scratch/review-*.md`
(newest actual modification time), and `.scratch/brief.md`. Linux (GNU `find`)
and Windows (`tern.fs` pre-check with PowerShell `LastWriteTimeUtc`) are supported; remote hc terminals and remote/unknown Tern source hosts
are refused rather than interpreting their paths on this machine. See the
[artifact guide](plugins/herd/README.md#local-artifacts) for configuration and limits.

The card shows an unknown **Model** as `—`. Status ages say `for AGE (from hc)`
when hc supplies the matching status timestamp, `for AGE (seen by Herd)` for a
change observed between polls, or `age unknown` when neither source is available.

| Key | Action |
|---|---|
| ↑ / ↓, k / j; Home / End, g / G; PgUp / PgDn | Select a terminal |
| Space, ← / → | Collapse or expand a parent branch in tree mode; ← on a leaf jumps to parent |
| P | Jump to the selected terminal's parent |
| ] / [ | Select next or previous blocked or errored terminal in this scope |
| 1–4, Tab / Shift+Tab | Filter: All, Needs you, Working, Done |
| / | Inline live search across name, address, agent, status, worktree, machine, and parent |
| S | Cycle sort order: Tree, Urgency, Turns, Name |
| u | Choose All terminals or a remembered/typed run label |
| n / N | Start an agent, template, shell, or custom command (`N` starts in the selected local worktree) |
| Enter / o, double-click | Focus or open the selected terminal's read-only Watch viewer |
| a | Open a new writable Attach split, never reused for Watch |
| p / d / z | Float (open if absent), dock, or park the read-only Watch viewer |
| l / t | Read logs into the logs card (`t` toggles 1.5 s live tail; card also cycles 40/120/300 lines and copies) |
| s / e | Send prompt (`s`, confirmed, never `--force`) or send quick-unblock keys (`e`) |
| L | Edit labels (`k=v`, `k=` removes) on the selected live terminal |
| x / K | Confirm an interrupt (`x`, working/blocked only) or confirm kill (`K`, live terminals) |
| R | Remove the selected finished terminal, or confirm pruning all finished terminals in scope |
| c / C | Copy the selected terminal's address (`c`) or worktree path (`C`) |
| w | Open the local worktree in a git block |
| f | Focus the selected subtree; press again to clear |
| h | Show or hide finished terminals |
| v | Toggle the Activity inbox; opening does not mark read |
| m | Mute or unmute transition toasts |
| r | Refresh now (also force-refreshes selected details and local artifacts) |
| Esc | Exit search typing, cancel armed clear, close Activity, close logs, clear search, or clear subtree focus |

Palette commands include **Open herd console** (`plugin.herd.open`), **Toggle Herd popup** (`plugin.herd.toggle_popup`), **Start herd agent…** (`plugin.herd.start_agent`), **Choose Herd run scope** (`plugin.herd.scope`), **Next / Previous Herd terminal that needs you** (`plugin.herd.next_needs`, `plugin.herd.previous_needs`), **Tile Herd Watch viewers** (`plugin.herd.tile_watchers`), and **Configure Herd artifacts** (`plugin.herd.artifacts`). Tern's Files pane also shows a **Start Herd agent in this folder** header button.

## How it works

The daemon half polls `hc ls --json --all` every two seconds and builds the terminal tree.
It looks for `hc` on PATH, then in `%LOCALAPPDATA%\Programs\herdr-core\hc.exe` on Windows, `$HOME/.local/bin`, `/usr/local/bin` and `/usr/bin`.
Only the selected terminal gets an `hc get` request; logs are read only when asked.
The block posts each action request where only window halves with the plugin can see it.
Exactly one of them claims it and opens the split, git block or dialog; no link goes to another client, so nothing reaches a system browser.
The host rechecks confirmed send/interrupt actions against its latest terminal list.
Status counts cross to the window through scope-specific surface metadata; no separate server is added.
Finished visibility (`h`) only hides rows: the full observation still records finishes
and exit codes for non-selected terminals. Removed or unreachable terminals are not
assumed finished. [The guide explains observation limits](plugins/herd/README.md#activity-inbox).
Needs-you navigation uses that console's existing list, never a discovery request
or extra list poll. Selecting a target clears subtree focus and shows **Needs you**;
no target leaves the current view unchanged and says so. A newly opened console
defers one navigation until its normal first list arrives; changing scope cancels
that pending navigation. Opening intent is consumed once, not replayed on reload.
Cached results are explicitly marked when stale.
Activity keeps the newest 100 observed transitions in shared local metadata, with a
head badge and `N unread` in the status line even when no agents are working.
Press **v** or click **Activity** to see timestamps, terminal names/addresses,
status and exit codes. **Mark read** and **Clear** affect the current run scope
in every console; opening it does neither. Run scopes contain only known run
associations from scoped snapshots or cached selected-terminal labels.
This is observed history, not a complete audit: a console must be open and polling,
and only transitions visible in successful snapshots can be retained. The first
snapshot establishes a baseline; old finished rows do not become new activity.
Retention is bounded to 100 events, 512 terminal baselines and 12 run associations
per terminal/event; after baseline retention fills, unknown addresses are
conservatively baselined rather than resurfacing old unread news.

## Configuration and privacy

No config file is needed. Filter, subtree focus, selected terminal, finished visibility, mute and run scope survive reloads in Tern's local plugin storage. Press **u**, click **Run…**, or choose **Choose Herd run scope** in the palette to switch between **All terminals** and a run label. The picker makes one `hc --json` request to discover live labels (which `hc ls` omits), and remembers up to 12 labels, including labels seen in selected-terminal details. Bare `hc --json` was verified on installed hc 0.1.18 to return an object with `commands`, `hidden_finished`, `machines` and full `terminals` records, including `labels`; no `labels.run` value was present in the inspected live or retained finished terminals. Run-label selection is exercised with fictional fixtures, not claimed as a live-run observation. Typed labels remain available when discovery fails or a run is no longer live. A block's `run=<id>` argument supplies its initial scope; the saved choice wins on reload.

The plugin reads terminal names, working directories, machine names, command-line details and, on request, terminal output through your local `hc`. Those can contain private data. Send and Interrupt affect real terminals after confirmation. Do not publish screenshots of your live window or copy real terminal output into fixtures; all shipped examples use `/home/alex`, `shop` and `build-box`.
Activity persists only bounded transition metadata and read state, never working
directories, prompts, terminal output or command arguments. Read/clear state is
shared: changing an event through one run also changes it in All terminals and
any other associated run. History storage errors are shown instead of silently
replacing unreadable history.

## Tests and screenshots

`test/typecheck.sh` statically type-checks the plugin against Tern's own Luau declarations. It
downloads a pinned `luau-lsp` and a pinned `tern.d.luau` (both SHA-256 verified, cached and reused)
and exits nonzero on any type error:

```sh
./test/typecheck.sh
# against types generated by your own Tern instead:
tern plugin types /tmp/tern-types && ./test/typecheck.sh --defs /tmp/tern-types/tern.d.luau
```

CI runs only that check, on pushes to `main` and on pull requests
([workflow](.github/workflows/typecheck.yml)). The screenshots below come from a local harness:
Tern is closed beta, requires an account and needs a graphics environment, so it cannot render in
ordinary public CI.

The harness copies the plugin, pins a fake `hc`, isolates Tern's config/state/data/cache and daemon/control sockets, checks its assertions, and writes PNGs plus evidence to ignored `test/shots/`. It refuses to send keys until the fake `hc` is confirmed. It never needs a real agent terminal. See [test/README.md](test/README.md).

```sh
./test/shoot.sh demo empty error deep transitions degraded remote
./test/shoot.sh --size 472x1240 demo
./test/shoot.sh --keys "2" demo
./test/shoot.sh --keys "l" demo
./test/shoot.sh --keys "sleep:2100" transitions
```

## Project layout

| Path | What |
|---|---|
| `plugins/herd/plugin.toml` | Installable plugin manifest and version (`0.6.0`) |
| `plugins/herd/host.luau` | Polling, state machine, status widget, popup RPCs, details, rendering, and terminal actions |
| `plugins/herd/hc.luau` | Typed `hc` CLI adapter, binary resolution, JSON parsers, and argv builders |
| `plugins/herd/tree.luau` | Pure tree, filter, search, sort, collapse, counts, and responsive column layout engine |
| `plugins/herd/window.luau` | Palette commands, shortcuts, popup mount, splits, Watch tiling, Files button, Carly integration, dialogs, and status segment |
| `plugins/herd/popup.luau` | Pure UI status-bar popover for live terminal counts, filtering, Watch, and confirmed Stop |
| `plugins/herd/popup.css` | Scoped stylesheet for the status-bar popover |
| `plugins/herd/common.luau` | Shared constants, executable candidates, normalized agent icons, and path/quoting helpers |
| `plugins/herd/activity.luau` | Shared bounded activity metadata, transition baselines, and unread state |
| `plugins/herd/herd.css` | Scoped responsive layout and light/dark theme styling |
| `plugins/herd/viewers.luau` | Bounded viewer registry with explicit read/write, host/session, and pane identity |
| `plugins/herd/artifacts.luau` | Bounded selected-only local artifact discovery (GNU find on Linux, `tern.fs` + PowerShell on Windows) |
| `test/` | Cross-platform type-check script, isolated screenshot harness, fake `hc`, and fictional fixtures |
| `docs/screenshots/` | Reviewed, metadata-stripped README screenshots |

[AGENTS.md](AGENTS.md) covers development, privacy, checks and releases.

## Third-party notices and license

MIT, see [LICENSE](LICENSE). The license covers this repository's code and documentation, not Tern, herdr-core or their trademarks. Screenshots show Tern rendering this plugin with fictional fixture data; Tern's interface and program icons belong to their respective owners. No Tern binary, fonts or third-party icon files are bundled.
