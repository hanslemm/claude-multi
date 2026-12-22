---
title: Glossary
summary: The words this manual uses.
sources: []
---
## Terms

- **Account**: one Claude login, with its own configuration folder `~/.claude-accounts/<slug>`.
- **Slug**: the short name of an account, used in folder names and in `claude-<slug>`.
- **Shared settings**: `~/.claude-shared/settings.json`, the settings that every account gets.
- **Overlay**: `~/.claude-shared/accounts/<slug>.json`, the settings that only one account gets, merged on top of the
  shared settings.
- **Render**: the content that `sync` writes into an account's `settings.json`: shared settings, overlay and theme.
- **Deepmerge**: a merge in which objects merge key by key, arrays get the new entries, and a single value of the
  second file wins.
- **Launcher**: the file `~/.claude-multi/bin/claude-<slug>`, which starts Claude Code as one account.
- **cuse**: the shell command that pins one account to the current terminal.
