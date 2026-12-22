---
title: A settings layer for each account
summary: You can now give one account its own settings, and a re-sync no longer removes them.
type: feat
pr: https://github.com/hanslemm/claude-multi/pull/6
---
## For everyone

Every account got the same settings, and a setting for one account only had to be typed into that account's file.
The next forced sync then removed it, with no warning. Now each account can have its own file of extra settings, and
every sync adds them on top of the shared settings. One command moves the extras that an account has today into
that file.

## In 30 seconds

- A new file `~/.claude-shared/accounts/<slug>.json` holds the settings of one account (its overlay).
- `sync`, `setup` and `relink` write the shared settings plus the overlay into that account's `settings.json`;
  `--force` keeps the overlay.
- `sync --adopt <slug>` moves what an account file has beyond the shared settings into its overlay, then re-syncs it.
- `--adopt` accepts only a registered account, and its dry run previews the result with the new overlay.
- An overlay that is not one JSON object (also a file with two JSON values) is refused, and the account file
  stays as it is.
- `status` shows how many accounts have an overlay.
- Every `python3` call runs in isolated mode, so a `json.py` in the current folder is never imported.

## How it fits

```diagram
{ "title": "sync merges the overlay on top of the shared settings",
  "nodes": [
    { "id": "shared", "label": "Shared settings.json", "sub": "~/.claude-shared/settings.json", "kind": "same" },
    { "id": "overlay", "label": "Overlay", "sub": "~/.claude-shared/accounts/<slug>.json", "kind": "new" },
    { "id": "sync", "label": "sync / setup / relink", "sub": "settings_render, sync_account", "kind": "changed" },
    { "id": "adopt", "label": "sync --adopt", "sub": "adopt_account", "kind": "new" },
    { "id": "account", "label": "Account settings.json", "sub": "~/.claude-accounts/<slug>/settings.json", "kind": "same" } ],
  "edges": [
    { "from": "shared", "to": "sync", "label": "base" },
    { "from": "overlay", "to": "sync", "label": "merged on top" },
    { "from": "sync", "to": "account", "label": "writes" },
    { "from": "account", "to": "adopt", "label": "own edits" },
    { "from": "adopt", "to": "overlay", "label": "writes once" } ],
  "steps": [
    { "title": "Adopt", "text": "--adopt takes the account's own edits and writes them into its overlay.", "on": ["account", "account>adopt", "adopt", "adopt>overlay", "overlay"] },
    { "title": "Sync", "text": "Every sync merges the overlay on top of the shared settings and writes the account file.", "on": ["shared", "overlay", "shared>sync", "overlay>sync", "sync", "sync>account", "account"] } ] }
```

## Engineering decisions

| Decision | Reason | Not chosen |
| --- | --- | --- |
| Merge the overlay at sync into the account's own file (A) | Smallest change; hooks and permission rules then work on both launch paths; the shared file still always wins on the launcher path | A per-account `--settings` file in each launcher (B): stale after a shared edit until the next sync. Launchers without `--settings` (C): drops the "shared file always wins" guarantee |
| Refuse an overlay that is not one JSON object, and write nothing | A deepmerge with a non-object replaces the whole file, and a plain copy drops the overlay | Copy the shared file and warn |
| `--adopt` adds only, and names each key that differs afterwards | A deepmerge cannot express a removed or changed shared entry | Write the whole account file as the overlay, which freezes every shared value for that account |
| Run Python with `-B` | The macOS system Python writes a cache under `~/Library/Caches`, also in `--dry-run` | Accept the cache file |

## What changed

| Where | What it does |
| --- | --- |
| `skills/claude-multi/scripts/claude-multi-setup.sh` | `settings_render` merges the overlay; `sync_account` refuses a broken overlay; `adopt_account` and `--adopt`; `status` counts overlays; every `python3` call runs with `-I`; version 1.7.0 |
| `tests/harness.sh` | T35 (overlay) and T36 (`--adopt`, and `-I` on every `python3` call) |
| `docs/design.md` | §19, the design and the test table |
| `README.md`, `skills/claude-multi/SKILL.md` | the new option and the overlay file |
| `docs/manual/` | a new manual: overview, account settings, glossary |

## Check it yourself

1. Run `tests/harness.sh T35 T36`. Expected: `PASS 2/2`.
2. Write `{"permissions": {"allow": ["Bash(own:*)"]}}` into `~/.claude-shared/accounts/<slug>.json`, then run
   `claude-multi sync`. Expected: `settings: <slug> synced (with its overlay)`, and the rule is in that account's
   `settings.json` only.
3. Run `claude-multi sync --force <slug>`. Expected: the rule is still there.

## Limits and open items

- A single value in an overlay (`model`, `permissions.defaultMode`) applies only to bare `claude` under `cuse`; the
  launchers pass the shared file with `--settings`, which outranks it.
- `--adopt` needs `python3`.
- When an account changed a shared hook entry from inside, `--adopt` copies the whole entry and warns. The user
  then keeps only the account's own part in the overlay by hand. An own entry beside a shared one gets no warning.
- The repository tags releases as `vX.Y.Z`; the manual reads only `X.Y.Z` tags, so this entry shows under "Unreleased".

## Words used here

- **Overlay**: a file with the settings of one account, merged on top of the shared settings.
- **Deepmerge**: a merge in which objects merge key by key, lists get the new entries, and a single value of the
  second file wins.
- **Launch path**: the way Claude Code starts: by the `claude-<slug>` launcher, or by bare `claude` after `cuse`.
