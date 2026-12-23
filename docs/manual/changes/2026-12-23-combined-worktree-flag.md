---
title: The joined flag -cw keeps the worktree
summary: A session that continues in a separate work folder now shows a command that names that folder.
type: fix
pr: https://github.com/hanslemm/claude-multi/pull/7
---
## For everyone

A session can work in a separate copy of the project folder. With one short way to continue such a session, the
command shown at the end left that folder out. The session then went on in the main folder, with no warning. The
command now names the folder. Update the tool to get the change.

## In 30 seconds

- Claude Code reads `-cw <name>` as `-c -w <name>`: continue the last conversation of that worktree.
- The launcher looked for `--worktree` and `-w` only, so for `-cw` the command was `claude-<slug> --resume <id>`.
- The launcher now leaves the command to Claude Code for `-cw`, as it does for `-w`.

## Engineering decisions

| Decision | Reason | Not chosen |
| --- | --- | --- |
| Add `-cw` to the rule, and not `-dw`, `-nw` or `-rw` | `-d`, `-n` and `-r` take the rest of the word as their value | Match each word that holds a `w`: a session name or a filter then changes the printed command |

## What changed

| Where | What it does |
| --- | --- |
| `skills/claude-multi/scripts/claude-multi-setup.sh` | The worktree rule in the launcher; version 1.7.1 |
| `tests/harness.sh` | T27: `-cw`, `-cw feat`, `-cwfeat`, and `-c` alone |
| `README.md`, `docs/design.md` §21 | The flag and the reason |

## Check it yourself

1. Run `tests/harness.sh T27`. Expected: `PASS 1/1`.
2. For a worktree with a conversation, run `claude-<slug> -cw <name>`, then `/exit`. Expected: the printed command
   holds `--worktree "<name>"`. Type `claude-<slug>` in place of `claude` to use it.

## Limits and open items

- Other joined forms, such as `-pw <name>` and `-ccw <name>`, still print a command that does not name the
  worktree. Version 1.7.2 corrects them.

## Words used here

- **Launcher**: the command `claude-<slug>`, which starts Claude Code as one account.
- **Worktree**: a second folder of the same git repository, with its own branch.
