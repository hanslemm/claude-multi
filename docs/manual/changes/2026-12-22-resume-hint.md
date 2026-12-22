---
title: The resume command names the account
summary: The command shown at the end of a session now opens that session again in any terminal.
type: fix
pr: https://github.com/hanslemm/claude-multi/pull/5
---
## For everyone

At the end of a session, the tool shows a command that opens the session again. That command did not say which
account the session belongs to, so it often failed in a new terminal. The command now names the account and works
in any terminal. Update the tool and open a new terminal to get the change.

## In 30 seconds

- Each launcher sets `CLAUDE_CODE_RESUME_HINT_COMMAND` to its own name, so Claude Code prints
  `claude-<slug> --resume <id>` at exit.
- `cuse <slug>` sets it for plain `claude` in that terminal, and `cuse default` removes it.
- A launcher started with `--worktree` or `-w` keeps Claude Code's own command, which names the worktree.
- It needs Claude Code 2.1.323 or later. An older version prints the old command.

## Engineering decisions

| Decision | Reason | Not chosen |
| --- | --- | --- |
| Use the variable that Claude Code has for wrapper scripts | The wrong command does not show at all | A second line after exit, printed by the shell function: the wrong command is still there |
| Leave the command alone for a worktree session | The variable holds a name only, so the worktree is lost and the session goes on in the main checkout with no warning | Name the launcher in every case |

## What changed

| Where | What it does |
| --- | --- |
| `skills/claude-multi/scripts/claude-multi-setup.sh` | The launcher, `cuse` and the help text; version 1.6.2 |
| `tests/harness.sh` | New asserts in T19 and T27 |
| `README.md`, `docs/design.md` §20 | The printed command and its limits |

## Check it yourself

1. Start `claude-<slug>`, type a prompt, then `/exit`. Expected: the last line is `claude-<slug> --resume <id>`.
2. Run that line in a new terminal. Expected: the session opens again.

## Limits and open items

- Flags that you type, such as `--model`, are not in the printed command.
- Plain `claude --worktree` after `cuse` prints a command that goes on in the main checkout. Add `--worktree <name>`.
- Other messages of Claude Code, for example after `/branch`, still say plain `claude`.
- A session that enters a worktree after its start is not checked.

## Words used here

- **Launcher**: the command `claude-<slug>`, which starts Claude Code as one account.
- **Worktree**: a second folder of the same git repository, with its own branch.
