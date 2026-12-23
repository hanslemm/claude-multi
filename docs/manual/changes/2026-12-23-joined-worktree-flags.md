---
title: Every joined worktree flag keeps the worktree
summary: Each short way to open a session in a separate work folder now ends with a command that names that folder.
type: fix
pr: https://github.com/hanslemm/claude-multi/pull/8
---
## For everyone

The last correction covered one short way to open a session in a separate copy of the project folder. A few other
short ways had the same fault: the command shown at the end left the folder out. All of them now name the folder.
Update the tool to get the change.

## In 30 seconds

- Claude Code accepts `-w` joined to `-c` and `-p` in one word, for example `-pw <name>` or `-pcw <name>`.
- `-pw` does not start print mode. It opens a normal session, which prints a resume command at exit.
- The launcher now leaves that command to Claude Code for each of these forms, as it does for `-w` and `-cw`.

## Engineering decisions

| Decision | Reason | Not chosen |
| --- | --- | --- |
| Match `w` after any number of the flags `c` and `p` | These are the only short flags that take no value and still start a session | Match each word that holds a `w`: `-nw` is a session name, so the command would change for no reason |

## What changed

| Where | What it does |
| --- | --- |
| `skills/claude-multi/scripts/claude-multi-setup.sh` | The worktree rule in the launcher; version 1.7.2 |
| `tests/harness.sh` | T27: seven more joined forms, and eight words that are not the worktree flag |
| `README.md`, `docs/design.md` §21 and §22 | The flags, and a correction of a wrong statement about `-p` |

## Check it yourself

1. Run `tests/harness.sh T27`. Expected: `PASS 1/1`.
2. Run `claude-<slug> -pw <name>`, change a file, then `/exit` and keep the worktree. Expected: the printed command
   holds `--worktree "<name>"`. Type `claude-<slug>` in place of `claude` to use it.

## Limits and open items

- When Claude Code removes the worktree at exit, it prints `claude --resume <id>`, without the account. Type
  `claude-<slug>` in place of `claude`.

## Words used here

- **Launcher**: the command `claude-<slug>`, which starts Claude Code as one account.
- **Worktree**: a second folder of the same git repository, with its own branch.
- **Print mode**: Claude Code answers one prompt, prints the answer and stops.
