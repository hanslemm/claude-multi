---
title: Account settings
summary: Each account's settings.json is the shared settings file plus that account's overlay, written by setup and sync.
sources: [skills/claude-multi/scripts/claude-multi-setup.sh, tests/harness.sh, docs/design.md, VERSION]
---
## Purpose

Bare `claude` after `cuse <slug>` reads the account's own `settings.json`. The launchers also pass the shared file
with `--settings`. This area keeps the account file equal to the shared file, plus the settings that only this
account has (its overlay), so that both ways to start Claude Code get the same permissions and hooks
(`docs/design.md` §13, §19).

## How it works

1. `settings_render` builds the content of one account file: the shared `settings.json`, merged with
   `~/.claude-shared/accounts/<slug>.json` when that file exists, and the account's own `theme`
   (`settings_render`, `overlay_file`).
2. The merge is `json_deepmerge`: objects merge, an array gets the overlay's entries after its own entries, and a
   single value of the overlay wins (`json_deepmerge`).
3. `sync_account` writes the result when the account file is absent, untouched (only `theme`), or "ours" (its
   checksum equals the one in `~/.claude-multi/settings-sync.tsv`). A file that someone edited is kept and
   reported, until `sync --force <slug>` (`sync_account`).
4. `sync --adopt <slug>` writes what the account file has beyond the shared file and its current overlay into the
   overlay. Then it re-syncs that account (`adopt_account`).
5. `status` prints `settings: <n> in sync, <p> pending, <m> modified`, and `· <k> with an overlay` when some
   accounts have one (`settings_status_line`).

```diagram
{ "title": "An account file is the shared file plus that account's overlay",
  "nodes": [
    { "id": "shared", "label": "Shared settings.json", "sub": "~/.claude-shared/settings.json" },
    { "id": "overlay", "label": "Overlay", "sub": "~/.claude-shared/accounts/<slug>.json" },
    { "id": "render", "label": "settings_render", "sub": "deepmerge, then the account's theme" },
    { "id": "account", "label": "Account settings.json", "sub": "~/.claude-accounts/<slug>/settings.json" } ],
  "edges": [
    { "from": "shared", "to": "render", "label": "base" },
    { "from": "overlay", "to": "render", "label": "merged on top" },
    { "from": "render", "to": "account", "label": "sync writes" } ] }
```

## Rules and invariants

- An overlay must be one JSON object, with nothing after it. When it is not, or when neither `jq` nor `python3`
  can merge it, `sync` writes nothing for that account and warns. So an overlay file is never dropped without a
  warning (`overlay_is_object`, `settings_render` returns 2, `sync_account`). This rule covers a regular file only:
  a folder or a broken link at the overlay path counts as "no overlay", and `sync` gives no warning (`overlay_file`).
- `sync --force <slug>` keeps the overlay: it writes the shared file plus the overlay.
- `--adopt` can only add. A shared entry that the account removed or changed comes back, and `--adopt` names
  each top-level key that differs from the old file (`adopt_account`).
- An account that changed a shared list entry from inside (its own hook added to a shared hook entry) gets a
  warning that names the list. The overlay then holds the whole changed entry, so the shared part is listed
  twice. Keep only the account's own part in the overlay, as an entry of its own (`adopt_account`, `near`).
  An own entry beside a shared one with the same matcher is an addition: no warning, because the shared
  entry is still in the account's list.
- `--adopt` accepts only a registered account. A plain sync re-syncs only those, so an overlay for another
  folder would never take effect (`adopt_account`).
- In a dry run, the re-sync preview uses the overlay that `--adopt` would write, so it shows the real result.
  The status line after a dry run shows the files as they are now (`overlay_file`, `ADOPT_PREVIEW`).
- The tool writes the overlay with mode 600 in a folder with mode 700. Only `--adopt` writes it; otherwise it is
  the user's file.
- An overlay that holds an API credential gets a warning that names the file, never the value
  (`overlay_credential_warning`).

## Data and interfaces

| Path | Written by | Holds |
| --- | --- | --- |
| `~/.claude-shared/settings.json` | the user (seeded once) | settings for every account |
| `~/.claude-shared/accounts/<slug>.json` | the user, or `sync --adopt` | settings for one account only |
| `~/.claude-accounts/<slug>/settings.json` | `setup`, `relink`, `sync` | the render: shared plus overlay plus theme |
| `~/.claude-multi/settings-sync.tsv` | `sync` | `slug<TAB>cksum` of the last file the tool wrote |

## Traps

- The launchers pass `--settings ~/.claude-shared/settings.json`, which outranks the account's own file. So a
  single value in an overlay (`model`, `permissions.defaultMode`) applies only to bare `claude` under `cuse`.
  Hooks and permission rules apply on both paths, because Claude Code merges those lists from all sources.
- A `/config` change inside an account writes the account file, not the overlay. Run `sync --adopt <slug>` to
  move it into the overlay, or the next `--force` removes it.
- `--adopt` needs `python3`. It runs Python with `-B`, because the macOS system Python otherwise writes a cache
  under `~/Library/Caches`, also during `--dry-run`.
- Every `python3` call of the script runs with `-I` (isolated mode). Without it, a `json.py` in the folder where
  the user runs the tool would be imported and run. T36 runs `--adopt` from such a folder, and checks the text
  of every `python3` call, because the branches without `jq` do not run on a Mac with `/usr/bin/jq`.

## How to check it

Run `tests/harness.sh T24 T35 T36`. T24 covers the sync without overlays, T35 the overlay, T36 `--adopt`. Each
case runs in a throwaway home folder.

## Sources

- `skills/claude-multi/scripts/claude-multi-setup.sh`: `settings_render`, `overlay_file`, `overlay_is_object`,
  `sync_account`, `adopt_account`, `settings_status_line`, `json_deepmerge`.
- `tests/harness.sh`: `case_T24`, `case_T35`, `case_T36`.
- `docs/design.md`: §13 (settings sync), §19 (the overlay).
