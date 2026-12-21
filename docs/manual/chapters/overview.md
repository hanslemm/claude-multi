---
title: Overview
summary: claude-multi gives each terminal its own Claude Code login, with one shared configuration for all accounts.
sources: [README.md, install.sh, skills/claude-multi/SKILL.md, CLAUDE.md, AGENTS.md, .markdownlint.jsonc]
---
## System map

claude-multi is one Bash script, `claude-multi-setup.sh`. It makes one configuration folder per Claude account and
links the shared parts into each folder (`skills/claude-multi/scripts/claude-multi-setup.sh`). The full design is in
`docs/design.md`; this manual explains the areas in short form, one chapter for each area.

```diagram
{ "title": "The script builds one folder per account from one shared folder",
  "nodes": [
    { "id": "script", "label": "claude-multi-setup.sh", "sub": "setup, sync, status, login, update" },
    { "id": "shared", "label": "~/.claude-shared", "sub": "settings.json, mcp.json, skills, memory" },
    { "id": "overlay", "label": "~/.claude-shared/accounts", "sub": "<slug>.json: one account's own settings" },
    { "id": "accounts", "label": "~/.claude-accounts/<slug>", "sub": "one CLAUDE_CONFIG_DIR per account" },
    { "id": "launcher", "label": "~/.claude-multi/bin/claude-<slug>", "sub": "starts Claude Code as that account" } ],
  "edges": [
    { "from": "script", "to": "shared", "label": "seeds once" },
    { "from": "script", "to": "accounts", "label": "creates and syncs" },
    { "from": "shared", "to": "accounts", "label": "linked and copied" },
    { "from": "overlay", "to": "accounts", "label": "merged by sync" },
    { "from": "launcher", "to": "accounts", "label": "runs as" } ] }
```

## Chapters

- [Account settings](settings.md): how each account's `settings.json` follows the shared file and its own overlay.
- [Glossary](glossary.md)

The other areas (discovery, links, memory, plugins, launchers, the default account) are not in this manual yet.
`docs/design.md` describes them, section by section.
