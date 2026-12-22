#!/usr/bin/env bash
# tests/harness.sh — the test matrix of docs/design.md §10 (T1–T18) + §12.6 (T19–T23) + §13.4 (T24–T25) + §14.3 (T26) + §15.3 (T27)
# + §16.9 (T12 rewritten, T28–T32) + §17.6 (T33) + §18 (T34) + §19 (T35–T36)
# for claude-multi-setup.sh.
#
# Usage:  [SCRIPT=<path>] [TEST_BASH=<bash>] [KEEP=1] tests/harness.sh [T1 T2 …]
#   SCRIPT     script under test (default: skills/claude-multi/scripts/claude-multi-setup.sh next to this repo)
#   TEST_BASH  bash binary that runs the script under test (default: the bash running this harness, so
#              `/bin/bash tests/harness.sh` tests under bash 3.2 on macOS and `bash tests/harness.sh` under
#              whatever `bash` resolves to). Note: a `BASH=…` environment variable cannot be honoured — bash
#              overwrites $BASH with its own path at startup, before any script line runs.
#   KEEP=1     keep every throwaway HOME (paths are printed) instead of removing them at the end.
#
# Every case builds its own throwaway HOME under `mktemp -d`; the real HOME is never read or written.
# The script under test always gets stdin from /dev/null; when the harness itself runs in a terminal (so the
# script could open /dev/tty and block on the §12.4 offers or the email prompt), `run_script` also hands every
# invocation that sets no CLAUDE_MULTI_INPUT of its own an EMPTY answers file — the §12.4 test hook at EOF asks
# nothing — so `tests/harness.sh` is deterministic from a terminal, from CI and from an agent's tool shell alike.
# Note: macOS script(1) exports SCRIPT=<typescript file>, which this harness would honour; pin SCRIPT under it.
# Runs under bash 3.2 (macOS /bin/bash) and bash 5 (Linux); BSD and GNU userland. No stat -f / stat -c:
# inodes via `ls -di`, mtimes via `find -newer` and `touch -r`, content via `cmp`.
# Assertions print `  ok: …` / `  FAIL: …`. The run ends with an `asserts: <ok> ok, <failed> failed` line and then
# `PASS <n>/<n>` (n = cases run) or `FAIL <f>/<n>` (f = cases with at least one failed assert or a crash); it exits
# non-zero on any failure. A case that crashes counts as a failed case and never stops the harness.

# shellcheck disable=SC2012,SC2016,SC2088,SC2329  # ls -ld/-di are the portable mode+inode readers; literal `$` and `~` in
#                                                   # description strings are intended; case_* run via "case_$name"
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(dirname "$HARNESS_DIR")
SCRIPT=${SCRIPT:-$REPO_ROOT/skills/claude-multi/scripts/claude-multi-setup.sh}
RUN_BASH=${TEST_BASH:-$BASH}
KEEP=${KEEP:-0}
TMP_BASE=${TMPDIR:-/tmp}; TMP_BASE=${TMP_BASE%/}
ZSH_BIN=$(command -v zsh 2>/dev/null)
TAB=$(printf '\t')
NL=$(printf '\nx'); NL=${NL%x}
RC_LINE='[ -f "$HOME/.claude-multi/aliases.sh" ] && . "$HOME/.claude-multi/aliases.sh"'
V1_RC_LINE='[ -f "$HOME/.claude-multi/aliases.zsh" ] && source "$HOME/.claude-multi/aliases.zsh"'
SHARED_NAMES="CLAUDE.md commands agents skills output-styles"
ALL_CASES="T1 T2 T3 T4 T5 T6 T7 T8 T9 T10 T11 T12 T13 T14 T15 T16 T17 T18 T19 T20 T21 T22 T23 T24 T25 T26 T27 T28 T29 T30 T31 T32 T33 T34 T35 T36"
# §16.3: the two allow rules every settings file gains, so a memory write is pre-approved on both paths
MEM_RULE_ACCT='Edit(~/.claude-accounts/*/projects/*/memory/**)'
MEM_RULE_STORE='Edit(~/.claude-shared/memory/**)'

TOTAL_OK=0
TOTAL_FAIL=0
CASES_RUN=0
CASES_FAIL=0
FIX=""        # fixture dir (stub payloads), created once
T=""          # per-case scratch dir; HOME is $T/home
H=""          # per-case HOME
KEPT_DIRS=""
VERSION_UNDER_TEST=""   # T34: what --version must print

# ---------- assertion primitives (only ever print one `  ok:` / `  FAIL:` line) ----------
ok()   { printf '  ok: %s\n' "$*"; }
fail() { printf '  FAIL: %s\n' "$*"; }

assert_true() { # desc cmd args…   (cmd's exit status decides)
  local desc=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else fail "$desc"; fi
}
assert_false() { # desc cmd args…
  local desc=$1; shift
  if "$@" >/dev/null 2>&1; then fail "$desc"; else ok "$desc"; fi
}
assert_eq() { # desc expected actual
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}
assert_ne() { # desc unexpected actual
  if [ "$2" != "$3" ]; then ok "$1"; else fail "$1 (still '$3')"; fi
}
assert_rc() { assert_eq "$1: exit $2" "$2" "$RC"; }
assert_file_has() { # desc file fixed-string
  if [ -f "$2" ] && grep -qF -- "$3" "$2"; then ok "$1"; else fail "$1 (no '$3' in ${2##*/})"; fi
}
assert_file_lacks() { # desc file fixed-string
  if [ -f "$2" ] && grep -qF -- "$3" "$2"; then fail "$1 (found '$3' in ${2##*/})"; else ok "$1"; fi
}
assert_file_line() { # desc file exact-line
  if [ -f "$2" ] && grep -qFx -- "$3" "$2"; then ok "$1"; else fail "$1 (no line '$3' in ${2##*/})"; fi
}
assert_file_matches() { # desc file ERE
  if [ -f "$2" ] && grep -qE -- "$3" "$2"; then ok "$1"; else fail "$1 (no match /$3/ in ${2##*/})"; fi
}
assert_file_empty() { # desc file
  if [ ! -s "$2" ]; then ok "$1"; else fail "$1 (${2##*/} has content: $(head -c 200 "$2" | tr '\n' '|'))"; fi
}
assert_first_line() { # desc file exact-first-line
  local got; got=$(head -n 1 "$2" 2>/dev/null)
  assert_eq "$1" "$3" "$got"
}
assert_exists()  { if [ -e "$2" ] || [ -L "$2" ]; then ok "$1"; else fail "$1 ($2 missing)"; fi; }
assert_absent()  { if [ -e "$2" ] || [ -L "$2" ]; then fail "$1 ($2 exists)"; else ok "$1"; fi; }
assert_dir()     { if [ -d "$2" ] && [ ! -L "$2" ]; then ok "$1"; else fail "$1 ($2 is not a real dir)"; fi; }
assert_link_to() { # desc link target
  local cur
  if [ -L "$2" ]; then
    cur=$(readlink "$2")
    if [ "$cur" = "$3" ]; then ok "$1"; else fail "$1 ($2 -> '$cur', expected '$3')"; fi
  else
    fail "$1 ($2 is not a symlink)"
  fi
}
mode_of() { ls -ld -- "$1" 2>/dev/null | cut -c1-10; }
assert_mode() { # desc path ls-mode-string
  local got; got=$(mode_of "$2")
  assert_eq "$1" "$3" "$got"
}
inode_of() { ls -di -- "$1" 2>/dev/null | awk '{print $1}'; }
assert_same_file() { # desc a b  (byte-identical)
  if cmp -s -- "$2" "$3"; then ok "$1"; else fail "$1 (${2##*/} differs from ${3##*/})"; fi
}
out_has()     { assert_file_has "$1" "$T/out" "$2"; }
out_lacks()   { assert_file_lacks "$1" "$T/out" "$2"; }
err_lacks()   { assert_file_lacks "$1" "$T/err" "$2"; }
out_line()    { assert_file_line "$1" "$T/out" "$2"; }
out_matches() { assert_file_matches "$1" "$T/out" "$2"; }
err_has()     { assert_file_has "$1" "$T/err" "$2"; }
err_matches() { assert_file_matches "$1" "$T/err" "$2"; }
count_matches() { grep -cE -- "$2" "$1" 2>/dev/null || true; }

# ---------- fixtures (payload files, written once, copied into every stub HOME) ----------
make_fixtures() {
  FIX=$(mktemp -d "$TMP_BASE/cmh-fix.XXXXXX") || { printf 'harness: mktemp failed\n' >&2; exit 1; }

  # stub claude: `auth login --email <x>` and `auth status` (§12.2/12.3) are recorded in $HOME/stub-claude.log and
  # answered from a marker file $CLAUDE_CONFIG_DIR/.stub-logged-in (login creates it; $HOME/stub-login-fails makes
  # login exit 1 instead; STUB_LOGIN_AS=<email> makes the marker — and so `auth status` — name that email instead of
  # the --email one). Every other invocation prints the two §10 lines, byte-identical to v1.0 (T14 asserts them),
  # and a third one with the command name for the exit hint (§20).
  cat > "$FIX/claude" <<'EOF'
#!/bin/sh
# stub claude: prints what a launcher handed it, exactly as docs/design.md §10 says; `auth login` / `auth status`
# (§12) are logged to $HOME/stub-claude.log and answered from the marker file $CLAUDE_CONFIG_DIR/.stub-logged-in
log=${HOME:-/tmp}/stub-claude.log
cfg=${CLAUDE_CONFIG_DIR-}
if [ "${1-}" = auth ]; then
  case "${2-}" in
    login)
      email=""; prev=""
      for a in "$@"; do [ "$prev" = --email ] && email=$a; prev=$a; done
      printf 'auth-login CLAUDE_CONFIG_DIR=%s KEY=%s TOKEN1=%s TOKEN2=%s ARGS=%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" \
        "${ANTHROPIC_API_KEY-<unset>}" "${ANTHROPIC_AUTH_TOKEN-<unset>}" "${CLAUDE_CODE_OAUTH_TOKEN-<unset>}" "$*" >> "$log"
      if [ -f "${HOME:-/tmp}/stub-login-fails" ]; then printf 'stub claude: login failed (stub-login-fails present)\n' >&2; exit 1; fi
      if [ -n "$cfg" ]; then mkdir -p "$cfg" && printf '%s\n' "${STUB_LOGIN_AS:-$email}" > "$cfg/.stub-logged-in"; fi
      printf 'stub claude: logged in as %s\n' "$email"
      exit 0 ;;
    status)
      printf 'auth-status CLAUDE_CONFIG_DIR=%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" >> "$log"
      if [ -n "$cfg" ] && [ -f "$cfg/.stub-logged-in" ]; then
        printf '{"loggedIn": true, "authMethod": "claude.ai", "email": "%s"}\n' "$(cat "$cfg/.stub-logged-in")"
      else
        printf '{"loggedIn": false, "authMethod": "none"}\n'
      fi
      exit 0 ;;
  esac
fi
printf 'stub claude CLAUDE_CONFIG_DIR=%s KEY=%s ARGS=%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" "${ANTHROPIC_API_KEY-<unset>}" "$*"
printf 'stub env AUTH_TOKEN=%s OAUTH=%s\n' "${ANTHROPIC_AUTH_TOKEN-<unset>}" "${CLAUDE_CODE_OAUTH_TOKEN-<unset>}"
printf 'stub hint=%s\n' "${CLAUDE_CODE_RESUME_HINT_COMMAND-<unset>}"
EOF

  # stub curl (T23): serves CLAUDE_MULTI_UPDATE_URL=file://… — copies the file to the -o target (stdout without -o),
  # exit 22 (curl's HTTP-error code under -f) when it is missing; every call is logged to $HOME/stub-curl.log
  cat > "$FIX/curl" <<'EOF'
#!/bin/sh
printf 'curl %s\n' "$*" >> "${HOME:-/tmp}/stub-curl.log"
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o | --output) shift; out=${1-} ;;
    -o?*) out=${1#-o} ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
src=${url#file://}
if [ ! -f "$src" ]; then printf 'stub curl: (22) not found: %s\n' "$url" >&2; exit 22; fi
if [ -n "$out" ]; then cp -- "$src" "$out"; else cat -- "$src"; fi
EOF

  # stub cswap: behaviour from bin/cswap.mode (json | export-only | ansi-only | broken); every call is logged
  cat > "$FIX/cswap" <<'EOF'
#!/bin/sh
d=$(cd "$(dirname "$0")" && pwd)
mode=$(cat "$d/cswap.mode" 2>/dev/null || printf broken)
printf '%s\n' "cswap $*" >> "$d/../../cswap.log"
sub=${1-}; arg=${2-}
case "$mode:$sub:$arg" in
  json:list:--json)                          cat "$d/cswap-list.json" ;;
  json:export:?*|export-only:export:?*)      cp "$d/cswap-export.json" "$arg" ;;
  json:list:|export-only:list:|ansi-only:list:) cat "$d/cswap-list.ansi" ;;
  *) printf 'cswap: unsupported in mode %s: %s\n' "$mode" "$*" >&2; exit 1 ;;
esac
EOF

  cat > "$FIX/cswap-list.json" <<'EOF'
{
  "active": 1,
  "accounts": [
    {"number": 1, "email": "alice@example.com", "organization": "Alice's Coffee Co.", "active": true},
    {"number": 2, "email": "hans@acme.test", "organization": "Acme GmbH", "active": false},
    {"number": 3, "email": "info@corp.test", "organization": "Corp Inc.", "active": false},
    {"number": 4, "email": "hans@mail.test", "organization": "personal", "active": false}
  ]
}
EOF

  cat > "$FIX/cswap-list5.json" <<'EOF'
{
  "active": 1,
  "accounts": [
    {"number": 1, "email": "alice@example.com", "organization": "Alice's Coffee Co.", "active": true},
    {"number": 2, "email": "hans@acme.test", "organization": "Acme GmbH", "active": false},
    {"number": 3, "email": "info@corp.test", "organization": "Corp Inc.", "active": false},
    {"number": 4, "email": "hans@mail.test", "organization": "personal", "active": false},
    {"number": 5, "email": "alice@other.test", "organization": "Other Org", "active": false}
  ]
}
EOF

  cat > "$FIX/cswap-export.json" <<'EOF'
{
  "version": 1,
  "accounts": [
    {"number": 1, "email": "alice@example.com", "organization": "Alice's Coffee Co.",
     "accessToken": "sk-ant-oat01-FAKETOKEN-alice", "refreshToken": "sk-ant-ort01-FAKETOKEN-alice"},
    {"number": 2, "email": "hans@acme.test", "organization": "Acme GmbH",
     "accessToken": "sk-ant-oat01-FAKETOKEN-hans1", "refreshToken": "sk-ant-ort01-FAKETOKEN-hans1"},
    {"number": 3, "email": "info@corp.test", "organization": "Corp Inc.",
     "accessToken": "sk-ant-oat01-FAKETOKEN-info", "refreshToken": "sk-ant-ort01-FAKETOKEN-info"},
    {"number": 4, "email": "hans@mail.test", "organization": "personal",
     "accessToken": "sk-ant-oat01-FAKETOKEN-hans2", "refreshToken": "sk-ant-ort01-FAKETOKEN-hans2"}
  ]
}
EOF

  # ANSI listing: <ESC> placeholders become real ESC bytes (awk -v processes the \033 escape)
  cat > "$FIX/cswap-list.ansi.tpl" <<'EOF'
<ESC>[1;36mClaude Code accounts<ESC>[0m
<ESC>[32m  1: alice@example.com<ESC>[0m  <ESC>[2m[Alice's Coffee Co.]<ESC>[0m  <ESC>[33m(active)<ESC>[0m
  2: hans@acme.test  <ESC>[2m[Acme GmbH]<ESC>[0m
  3: info@corp.test  <ESC>[2m[Corp Inc.]<ESC>[0m
  4: hans@mail.test  <ESC>[2m[personal]<ESC>[0m
<ESC>[2mUse 'cswap use <n>' to switch the default account.<ESC>[0m
EOF
  awk -v esc='\033' '{ gsub(/<ESC>/, esc); print }' "$FIX/cswap-list.ansi.tpl" > "$FIX/cswap-list.ansi"

  cat > "$FIX/failing-tool" <<'EOF'
#!/bin/sh
printf 'stub %s: not available in this test\n' "$0" >&2
exit 1
EOF

  cat > "$FIX/seed-settings.json" <<'EOF'
{
  "theme": "dark",
  "permissions": { "allow": ["Bash(ls:*)"] },
  "note": "Alice's settings — seeded from ~/.claude/settings.json"
}
EOF

  cat > "$FIX/seed-claude.json" <<'EOF'
{
  "mcpServers": {
    "demo": { "command": "echo", "args": ["hi"] }
  },
  "oauthAccount": { "emailAddress": "alice@example.com", "organizationName": "Alice's Coffee Co." },
  "projects": {},
  "numStartups": 3
}
EOF

  # T14 driver: run inside `zsh -f -c` / `bash --norc --noprofile -c`; writes one file per probe into $P
  cat > "$FIX/t14-driver.sh" <<'EOF'
[ -n "${BASH_VERSION:-}" ] && shopt -s expand_aliases
cfg() { printf '%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" > "$P/$1.cfg"; }
key() { printf '%s\n' "${ANTHROPIC_API_KEY-<unset>}" > "$P/$1.key"; }
export ANTHROPIC_API_KEY=sk-ant-LEAK
export ANTHROPIC_AUTH_TOKEN=tok-LEAK
export CLAUDE_CODE_OAUTH_TOKEN=oauth-LEAK
unset CLAUDE_CONFIG_DIR
state=mine; mark=mine; slot=mine; slug=mine; email=mine
. "$HOME/.claude-multi/aliases.sh" > "$P/source.out" 2> "$P/source.err"; echo $? > "$P/source.rc"
cfg after-source; key after-source
cwho > "$P/cwho-unpinned.out" 2> "$P/cwho-unpinned.err"; echo $? > "$P/cwho-unpinned.rc"
cuse > "$P/cuse-noarg.out" 2> "$P/cuse-noarg.err"; echo $? > "$P/cuse-noarg.rc"
cuse nonexistent > "$P/cuse-missing.out" 2> "$P/cuse-missing.err"; echo $? > "$P/cuse-missing.rc"
cfg cuse-missing
cuse hans-mail > "$P/cuse-slug.out" 2> "$P/cuse-slug.err"; echo $? > "$P/cuse-slug.rc"
cfg cuse-slug
cwho > "$P/cwho-pinned.out" 2> "$P/cwho-pinned.err"; echo $? > "$P/cwho-pinned.rc"
cuse 1 > "$P/cuse-slot.out" 2> "$P/cuse-slot.err"; echo $? > "$P/cuse-slot.rc"
cfg cuse-slot
claude-hans-acme --print hello > "$P/launcher-fn.out" 2> "$P/launcher-fn.err"; echo $? > "$P/launcher-fn.rc"
cfg launcher-fn; key launcher-fn
eval 'claude3 mcp list' > "$P/launcher-alias.out" 2> "$P/launcher-alias.err"; echo $? > "$P/launcher-alias.rc"
( PATH=/usr/bin:/bin; claude-alice ) > "$P/launcher-nobin.out" 2>&1; echo $? > "$P/launcher-nobin.rc"
_claude_multi_run nosuchslug > "$P/launcher-nodir.out" 2>&1; echo $? > "$P/launcher-nodir.rc"
_claude_multi_find 4 > "$P/find-slot.out" 2>&1
_claude_multi_find alice > "$P/find-slug.out" 2>&1
_claude_multi_find nope > "$P/find-none.out" 2>&1
_claude_multi_accounts > "$P/accounts.out" 2>&1
cuse default > "$P/cuse-default.out" 2> "$P/cuse-default.err"; echo $? > "$P/cuse-default.rc"
cfg cuse-default
cwho > "$P/cwho-after-default.out" 2>&1
key final
printf '%s\n' "$state|$mark|$slot|$slug|$email" > "$P/globals.out"
exit 0
EOF

  # T19 driver (§12.1): the `claude-multi` umbrella + CLAUDE_MULTI_ACCOUNT, run inside `zsh -f -c` / `bash --norc -c`
  cat > "$FIX/t19-driver.sh" <<'EOF'
[ -n "${BASH_VERSION:-}" ] && shopt -s expand_aliases
cfg() { printf '%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" > "$P/$1.cfg"; }
acct() { printf '%s\n' "${CLAUDE_MULTI_ACCOUNT-<unset>}" > "$P/$1.acct"; }
exported() { sh -c 'printf "%s|%s\n" "${CLAUDE_CONFIG_DIR-<unset>}" "${CLAUDE_MULTI_ACCOUNT-<unset>}"' > "$P/$1.exported"; }
hint() { claude | grep '^stub hint=' > "$P/$1.hint"; }   # what plain `claude`, a child process, is told
unset CLAUDE_CONFIG_DIR CLAUDE_MULTI_ACCOUNT CLAUDE_CODE_RESUME_HINT_COMMAND
. "$HOME/.claude-multi/aliases.sh" > "$P/source.out" 2> "$P/source.err"; echo $? > "$P/source.rc"
cfg after-source; acct after-source; hint after-source
type claude-multi > "$P/type.out" 2>&1
claude-multi who > "$P/who.out" 2> "$P/who.err"; echo $? > "$P/who.rc"
cwho > "$P/cwho.out" 2> "$P/cwho.err"
claude-multi use info > "$P/use.out" 2> "$P/use.err"; echo $? > "$P/use.rc"
cfg use; acct use; exported use; hint use
claude-hans-mail > "$P/other-launcher.out" 2>&1
claude-multi who > "$P/who-pinned.out" 2>&1
cwho > "$P/cwho-pinned.out" 2>&1
claude-multi status > "$P/status.out" 2> "$P/status.err"; echo $? > "$P/status.rc"
"$HOME/.claude-multi/claude-multi-setup.sh" status > "$P/status-direct.out" 2> "$P/status-direct.err"
claude-multi use default > "$P/default.out" 2> "$P/default.err"; echo $? > "$P/default.rc"
cfg default; acct default; exported default; hint default
cuse hans-mail > "$P/cuse.out" 2>&1; echo $? > "$P/cuse.rc"
acct cuse; exported cuse
cuse default > /dev/null 2>&1
acct cuse-default; cfg cuse-default
claude-multi use nonexistent > "$P/use-missing.out" 2> "$P/use-missing.err"; echo $? > "$P/use-missing.rc"
acct use-missing
claude-multi help > "$P/help.out" 2> "$P/help.err"; echo $? > "$P/help.rc"
claude-multi > "$P/noarg.out" 2> "$P/noarg.err"; echo $? > "$P/noarg.rc"
claude-multi --help > "$P/dashhelp.out" 2>&1; echo $? > "$P/dashhelp.rc"
rm -f "$HOME/.claude-accounts/info/skills"
claude-multi relink > "$P/relink.out" 2> "$P/relink.err"; echo $? > "$P/relink.rc"
claude-multi --dry-run > "$P/dryrun.out" 2>&1; echo $? > "$P/dryrun.rc"
claude-multi --version > "$P/version.out" 2>&1; echo $? > "$P/version.rc"
cfg final; acct final
exit 0
EOF
}

# ---------- per-case HOME ----------
new_home() { # a fresh HOME with bin/claude, a seeded ~/.claude, ~/.claude.json and ~/.zshrc; no cswap yet
  T=$(mktemp -d "$TMP_BASE/cmh.XXXXXX") || { printf '  FAIL: mktemp failed\n'; exit 1; }
  H="$T/home"
  mkdir -p "$H/bin" "$T/tmp" "$H/.claude/skills/demo" "$H/.claude/commands" "$H/.claude/plugins"
  cp "$FIX/claude" "$H/bin/claude"; chmod 755 "$H/bin/claude"
  cp "$FIX/seed-settings.json" "$H/.claude/settings.json"
  printf '{"version": 2, "plugins": {}}\n' > "$H/.claude/plugins/installed_plugins.json"   # the default account has started once
  cp "$FIX/seed-claude.json" "$H/.claude.json"
  printf '# seed CLAUDE.md\n' > "$H/.claude/CLAUDE.md"
  printf '%s\n' '---' 'name: demo' '---' "A demo skill (Alice's)." > "$H/.claude/skills/demo/SKILL.md"
  printf 'echo hi\n' > "$H/.claude/commands/hi.md"
  printf '# seeded zshrc\n' > "$H/.zshrc"
  # snapshots for "untouched" assertions
  cp "$H/.zshrc" "$T/zshrc.seed"
  cp "$H/.claude.json" "$T/claude.json.seed"
  snapshot_seed
  touch "$T/stamp-seed"
}
snapshot_seed() { ( cd "$H" && find .claude .claude.json | sort ) > "$T/claude-tree.seed"; }
teardown_home() {
  [ -n "$T" ] || return 0
  if [ "$KEEP" = 1 ]; then KEPT_DIRS="$KEPT_DIRS $T"; else rm -rf "$T"; fi
  T=""; H=""
}
set_cswap() { # json | json5 | export-only | ansi-only | broken | absent
  rm -f "$H/bin/cswap" "$H/bin/cswap.mode" "$H/bin/cswap-list.json" "$H/bin/cswap-export.json" "$H/bin/cswap-list.ansi"
  [ "$1" = absent ] && return 0
  cp "$FIX/cswap" "$H/bin/cswap"; chmod 755 "$H/bin/cswap"
  case "$1" in
    json5) printf 'json\n' > "$H/bin/cswap.mode"; cp "$FIX/cswap-list5.json" "$H/bin/cswap-list.json" ;;
    *)     printf '%s\n' "$1" > "$H/bin/cswap.mode"; cp "$FIX/cswap-list.json" "$H/bin/cswap-list.json" ;;
  esac
  cp "$FIX/cswap-export.json" "$H/bin/cswap-export.json"
  cp "$FIX/cswap-list.ansi" "$H/bin/cswap-list.ansi"
}
shadow_tools() { # make jq and python3 fail inside this HOME's PATH
  local t
  for t in "$@"; do cp "$FIX/failing-tool" "$H/bin/$t"; chmod 755 "$H/bin/$t"; done
}
stamp() { touch "$T/stamp"; sleep 1; }
newer_than() { # stamp-file → paths under $H (except bin/) modified after it
  find "$H" -newer "$1" ! -path "$H/bin" ! -path "$H/bin/*" 2>/dev/null | sort
}

# ---------- running the script under test ----------
RC=0
HAVE_TTY=0; ( : < /dev/tty ) 2>/dev/null && HAVE_TTY=1   # the script would read /dev/tty for its prompts (§4 step 4, §12.4)
run_script() { # [VAR=value …] -- args…   → $T/out, $T/err, $RC; a 60 s watchdog kills a hung script
  local pid wd n own_input=0
  local -a extra
  extra=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    case "$1" in CLAUDE_MULTI_INPUT=*) own_input=1 ;; esac
    extra[${#extra[@]}]=$1; shift
  done
  [ "${1-}" = "--" ] && shift
  # in a terminal the script would block on /dev/tty (offers, email prompt) until the watchdog: hand it an EMPTY
  # answers file instead — the §12.4 hook at EOF asks nothing, which is what a tty-less run gets anyway
  if [ "$HAVE_TTY" = 1 ] && [ "$own_input" = 0 ]; then
    : > "$T/no-answers"
    extra[${#extra[@]}]="CLAUDE_MULTI_INPUT=$T/no-answers"
  fi
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" TMPDIR="$T/tmp" SHELL=/bin/zsh TERM=dumb \
    ${extra[@]+"${extra[@]}"} "$RUN_BASH" "$SCRIPT" "$@" > "$T/out" 2> "$T/err" < /dev/null &
  pid=$!
  ( n=0; while [ "$n" -lt 60 ]; do sleep 1; n=$((n + 1)); kill -0 "$pid" 2>/dev/null || exit 0; done
    kill "$pid" 2>/dev/null ) &
  wd=$!
  wait "$pid"; RC=$?
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  return 0
}

# ---------- shared assertion bundles ----------
assert_seed_untouched() { # ~/.claude, ~/.claude.json and the rc files are exactly as seeded
  local tree
  tree=$( cd "$H" && find .claude .claude.json | sort )
  assert_eq "~/.claude tree unchanged" "$(cat "$T/claude-tree.seed")" "$tree"
  assert_eq "nothing under ~/.claude modified" "" "$(find "$H/.claude" "$H/.claude.json" -newer "$T/stamp-seed" | sort)"
  assert_same_file "~/.claude.json byte-identical" "$T/claude.json.seed" "$H/.claude.json"
}
assert_rc_untouched() {
  assert_same_file "~/.zshrc untouched" "$T/zshrc.seed" "$H/.zshrc"
  assert_absent "no ~/.bashrc created" "$H/.bashrc"
}
assert_account_dir() { # slug → dir 700 + 5 absolute symlinks into ~/.claude-shared + plugins -> ~/.claude/plugins
  local slug=$1 n
  assert_dir "dir $slug exists" "$H/.claude-accounts/$slug"
  assert_mode "dir $slug is mode 700" "$H/.claude-accounts/$slug" "drwx------"
  for n in $SHARED_NAMES; do
    assert_link_to "$slug/$n -> shared (absolute)" "$H/.claude-accounts/$slug/$n" "$H/.claude-shared/$n"
  done
  assert_link_to "$slug/plugins -> ~/.claude/plugins (absolute)" "$H/.claude-accounts/$slug/plugins" "$H/.claude/plugins"
}
assert_registry_row() { # slot email slug
  assert_file_line "accounts.tsv row $1 $2 $3" "$H/.claude-multi/accounts.tsv" "$1${TAB}$2${TAB}$3"
}
registry_rows() { grep -v '^#' "$H/.claude-multi/accounts.tsv" 2>/dev/null | grep -c . || true; }
assert_aliases_parse() {
  local f="$H/.claude-multi/aliases.sh"
  assert_exists "aliases.sh exists" "$f"
  if [ -n "$ZSH_BIN" ]; then assert_true "zsh -n aliases.sh" "$ZSH_BIN" -n "$f"; else fail "zsh not installed (needed for zsh -n)"; fi
  assert_true "bash -n aliases.sh ($RUN_BASH)" "$RUN_BASH" -n "$f"
  [ -x /bin/bash ] && assert_true "bash -n aliases.sh (/bin/bash)" /bin/bash -n "$f"
}
assert_four_accounts() { # the T1–T4 result
  assert_rc "setup" 0
  assert_account_dir alice
  assert_account_dir hans-acme
  assert_account_dir info
  assert_account_dir hans-mail
  assert_eq "exactly 4 account dirs" "4" "$(find "$H/.claude-accounts" -mindepth 1 -maxdepth 1 2>/dev/null | grep -c .)"
  assert_first_line "accounts.tsv v2 header" "$H/.claude-multi/accounts.tsv" \
    '# claude-multi accounts: slot<TAB>email<TAB>slug. Edit with `claude-multi-setup.sh add|remove`.'
  assert_registry_row 1 alice@example.com alice
  assert_registry_row 2 hans@acme.test hans-acme
  assert_registry_row 3 info@corp.test info
  assert_registry_row 4 hans@mail.test hans-mail
  assert_eq "accounts.tsv has 4 rows" "4" "$(registry_rows)"
  assert_aliases_parse
  assert_seed_untouched
  assert_rc_untouched
  out_matches "summary: alice line" '^  1 +claude-alice +alice@example.com +'"$H"'/\.claude-accounts/alice$'
  out_matches "summary: login hint for hans-mail" '^  claude-multi login hans-mail +\(hans@mail\.test\)'
  out_has "summary: Shared config line" "Shared config: "
  out_has "summary: Aliases line" "Aliases: "
  out_has "summary: rc file line" "rc file: "
}
assert_shared_seeded() {
  assert_file_has "shared settings.json carries the seed's allow rule" "$H/.claude-shared/settings.json" '"Bash(ls:*)"'
  if command -v jq >/dev/null 2>&1; then   # §16.3: the seed, plus the two memory rules at the end of permissions.allow — key order kept
    assert_eq "shared settings.json = the seed + the two memory allow rules, nothing else disturbed" \
      "$(jq -c --arg a "$MEM_RULE_ACCT" --arg b "$MEM_RULE_STORE" '.permissions.allow += [$a, $b]' "$H/.claude/settings.json" 2>/dev/null)" \
      "$(jq -c . "$H/.claude-shared/settings.json" 2>/dev/null)"
  fi
  assert_dir "shared skills is a real copied dir" "$H/.claude-shared/skills"
  assert_same_file "shared skills/demo/SKILL.md copied" "$H/.claude/skills/demo/SKILL.md" "$H/.claude-shared/skills/demo/SKILL.md"
  assert_same_file "shared commands/hi.md copied" "$H/.claude/commands/hi.md" "$H/.claude-shared/commands/hi.md"
  assert_dir "shared agents dir created" "$H/.claude-shared/agents"
  assert_same_file "shared CLAUDE.md copied" "$H/.claude/CLAUDE.md" "$H/.claude-shared/CLAUDE.md"
  assert_file_has "shared mcp.json carries the demo server from ~/.claude.json" "$H/.claude-shared/mcp.json" '"demo"'
  assert_file_lacks "shared mcp.json carries nothing but mcpServers" "$H/.claude-shared/mcp.json" 'oauthAccount'
  assert_mode "shared mcp.json is mode 600 (it may carry MCP server tokens)" "$H/.claude-shared/mcp.json" "-rw-------"
  if command -v jq >/dev/null 2>&1; then
    assert_eq "shared mcp.json .mcpServers.demo.command" "echo" "$(jq -r '.mcpServers.demo.command' "$H/.claude-shared/mcp.json" 2>/dev/null)"
  fi
}

# ---------- cases ----------
case_T1() { # cswap list --json, 4 accounts
  set_cswap json
  run_script -- setup
  assert_four_accounts
  assert_shared_seeded
  out_matches "source is cswap list --json" '^Accounts \(source: .*list --json'
}

case_T2() { # export-only cswap: list --json fails
  set_cswap export-only
  run_script -- setup
  assert_four_accounts
  assert_shared_seeded
  out_matches "source is cswap export" '^Accounts \(source: .*cswap export'
  assert_eq "no claude-multi.* left under TMPDIR" "" "$(find "$T/tmp" -name 'claude-multi*' 2>/dev/null)"
  assert_eq "no export.json left anywhere under TMPDIR" "" "$(find "$T/tmp" -name '*.json' 2>/dev/null)"
  assert_file_lacks "no token printed on stdout" "$T/out" FAKETOKEN
  assert_file_lacks "no token printed on stderr" "$T/err" FAKETOKEN
}

case_T3() { # ANSI-only cswap
  set_cswap ansi-only
  run_script -- setup
  assert_four_accounts
  assert_shared_seeded
  out_matches "source is the scraped listing" '^Accounts \(source: .*[Ss]crap'
}

case_T4() { # jq + python3 shadowed with failing stubs
  set_cswap json
  shadow_tools jq python3
  run_script -- setup
  assert_four_accounts
  err_has "warning about mcp.json without jq/python3" "warning:"
  err_has "warning names mcp.json" "mcp.json"
  assert_file_has "mcp.json still seeded (empty mcpServers)" "$H/.claude-shared/mcp.json" '"mcpServers"'
}

case_T5() { # no cswap: add, add --slot 5, add again
  set_cswap absent
  run_script -- add a@x.test
  assert_rc "add a@x.test" 0
  assert_registry_row 1 a@x.test a
  assert_dir "dir a exists" "$H/.claude-accounts/a"
  run_script -- add b@y.test --slot 5
  assert_rc "add b@y.test --slot 5" 0
  assert_registry_row 1 a@x.test a
  assert_registry_row 5 b@y.test b
  assert_eq "accounts.tsv has 2 rows" "2" "$(registry_rows)"
  assert_dir "dir b exists" "$H/.claude-accounts/b"
  assert_file_matches "launcher claude-a defined" "$H/.claude-multi/aliases.sh" '^claude-a\(\)'
  assert_file_matches "launcher claude-b defined" "$H/.claude-multi/aliases.sh" '^claude-b\(\)'
  assert_file_line "alias claude1 -> claude-a" "$H/.claude-multi/aliases.sh" "alias claude1='claude-a'"
  assert_file_line "alias claude5 -> claude-b" "$H/.claude-multi/aliases.sh" "alias claude5='claude-b'"
  out_matches "summary lists slot 5 launcher" '^  5 +claude-b +b@y\.test +'
  cp "$H/.claude-multi/accounts.tsv" "$T/registry.before" 2>/dev/null
  run_script -- add a@x.test
  assert_rc "add a@x.test again" 0
  out_has "second add is a no-op" "No changes"
  assert_same_file "registry unchanged by the repeated add" "$T/registry.before" "$H/.claude-multi/accounts.tsv"
  run_script -- add c@z.test --slot 5
  assert_rc "add with a taken slot" 1
  err_matches "taken slot reported as error:" '^error: '
  assert_eq "taken slot registered nothing" "2" "$(registry_rows)"
  assert_rc_untouched
}

case_T6() { # ACCOUNT_ROWS with a broken cswap in PATH
  set_cswap broken
  run_script "ACCOUNT_ROWS=1${TAB}alice@example.com${NL}2${TAB}bob@example.com" -- setup
  assert_rc "setup" 0
  assert_account_dir alice
  assert_account_dir bob
  assert_registry_row 1 alice@example.com alice
  assert_registry_row 2 bob@example.com bob
  assert_absent "cswap was never consulted" "$T/cswap.log"
  out_matches "source is ACCOUNT_ROWS" '^Accounts \(source: .*ACCOUNT_ROWS'
  assert_seed_untouched
}

case_T7() { # no cswap, no registry, --no-input, stdin not a tty
  set_cswap absent
  run_script -- --no-input
  assert_rc "setup --no-input with nothing to discover" 1
  err_matches "stderr starts with 'error: '" '^error: '
  err_has "message names ACCOUNT_ROWS" "ACCOUNT_ROWS"
  err_has "message names add" "add"
  assert_absent "no account dirs created" "$H/.claude-accounts"
  assert_seed_untouched
}

case_T8() { # --dry-run on a fresh HOME
  set_cswap json
  run_script -- --dry-run
  assert_rc "dry-run" 0
  out_matches "at least one 'would' line" '^  \[dry-run\] would '
  assert_absent "nothing created: ~/.claude-multi" "$H/.claude-multi"
  assert_absent "nothing created: ~/.claude-accounts" "$H/.claude-accounts"
  assert_absent "nothing created: ~/.claude-shared" "$H/.claude-shared"
  assert_eq "no '  + ' change lines in dry-run" "0" "$(count_matches "$T/out" '^  \+ ')"
  assert_seed_untouched
  assert_rc_untouched
}

case_T9() { # second run is a no-op
  set_cswap json
  run_script -- setup
  assert_rc "first run" 0
  ( cd "$H" && find . ! -path './bin*' | sort ) > "$T/tree.1"
  touch -r "$H/.claude-multi/aliases.sh" "$T/aliases.ref" 2>/dev/null
  stamp
  run_script -- setup
  assert_rc "second run" 0
  out_line "second run says No changes" "No changes — everything was already in place."
  assert_eq "no '  + ' change lines" "0" "$(count_matches "$T/out" '^  \+ ')"
  assert_eq "nothing under HOME modified" "" "$(newer_than "$T/stamp")"
  assert_eq "same file tree" "$(cat "$T/tree.1")" "$( cd "$H" && find . ! -path './bin*' | sort )"
  assert_eq "aliases.sh mtime unchanged (not newer than ref)" "" "$(find "$H/.claude-multi/aliases.sh" -newer "$T/aliases.ref" 2>/dev/null)"
  assert_eq "aliases.sh mtime unchanged (ref not newer)" "" "$(find "$T/aliases.ref" -newer "$H/.claude-multi/aliases.sh" 2>/dev/null)"
  # §9: a seeded shared file is never overwritten — edit two of them, re-run, the edits survive
  printf '{"user":"edited"}\n' > "$H/.claude-shared/settings.json"
  printf '# mine\n' >> "$H/.claude-shared/CLAUDE.md"
  run_script -- setup
  assert_rc "third run after editing shared files" 0
  assert_file_has "seeded settings.json not overwritten" "$H/.claude-shared/settings.json" '"edited"'
  assert_file_has "seeded CLAUDE.md not overwritten" "$H/.claude-shared/CLAUDE.md" '# mine'
}

case_T10() { # a 5th account appears in cswap
  local i1 i2 i3 i4 rows
  set_cswap json
  run_script -- setup
  assert_rc "first run" 0
  i1=$(inode_of "$H/.claude-accounts/alice"); i2=$(inode_of "$H/.claude-accounts/hans-acme")
  i3=$(inode_of "$H/.claude-accounts/info");  i4=$(inode_of "$H/.claude-accounts/hans-mail")
  rows=$(registry_rows)
  set_cswap json5
  run_script -- setup
  assert_rc "second run with 5 accounts" 0
  assert_eq "alice dir same inode" "$i1" "$(inode_of "$H/.claude-accounts/alice")"
  assert_eq "hans-acme dir same inode" "$i2" "$(inode_of "$H/.claude-accounts/hans-acme")"
  assert_eq "info dir same inode" "$i3" "$(inode_of "$H/.claude-accounts/info")"
  assert_eq "hans-mail dir same inode" "$i4" "$(inode_of "$H/.claude-accounts/hans-mail")"
  assert_account_dir alice-other
  assert_registry_row 5 alice@other.test alice-other
  assert_eq "registry gained exactly one row" "$((rows + 1))" "$(registry_rows)"
  assert_file_line "alias claude5 -> claude-alice-other" "$H/.claude-multi/aliases.sh" "alias claude5='claude-alice-other'"
  assert_file_matches "launcher claude-alice-other defined" "$H/.claude-multi/aliases.sh" '^claude-alice-other\(\)'
  assert_registry_row 1 alice@example.com alice
}

case_T11() { # --relink after deleting one link
  set_cswap json
  run_script -- setup
  assert_rc "first run" 0
  stamp
  rm -f "$H/.claude-accounts/info/skills"
  run_script -- --relink
  assert_rc "--relink" 0
  assert_link_to "info/skills restored" "$H/.claude-accounts/info/skills" "$H/.claude-shared/skills"
  assert_eq "exactly one change line" "1" "$(count_matches "$T/out" '^  \+ ')"
  out_matches "the change line is the relink" '^  \+ .*info/skills'
  assert_eq "nothing else modified" "" "$(newer_than "$T/stamp" | grep -v -x -e "$H/.claude-accounts/info" -e "$H/.claude-accounts/info/skills")"
  assert_eq "aliases.sh not regenerated" "" "$(find "$H/.claude-multi/aliases.sh" -newer "$T/stamp" 2>/dev/null)"
}

case_T12() { # per-repo memory (§16): the folder lives in ~/.claude-shared/memory/<p>; ~/.claude and every account link to it
  local pa="-Users-x-repo-a" pb="-Users-x-repo-b" pc="-Users-x-repo-c" pd="-Users-x-repo-d"
  local store="$H/.claude-shared/memory" seedp="$H/.claude/projects" ia tree
  set_cswap absent
  mkdir -p "$seedp/$pa/memory" "$seedp/$pb/memory" "$seedp/$pc"
  printf '# memory a\n' > "$seedp/$pa/memory/MEMORY.md"
  printf '{}\n' > "$seedp/$pc/session.jsonl"
  cp "$seedp/$pa/memory/MEMORY.md" "$T/memory-a.before"
  ia=$(inode_of "$seedp/$pa/memory")
  tree=$( cd "$H" && find .claude .claude.json ! -path '*/memory' ! -path '*/memory/*' | sort )
  mkdir -p "$H/.claude-accounts/alice/projects/$pa/memory"          # alice: EMPTY real dir → replaced
  mkdir -p "$H/.claude-accounts/bob/projects/$pa/memory"            # bob: non-empty real dir → warned, kept
  printf 'bob notes\n' > "$H/.claude-accounts/bob/projects/$pa/memory/NOTES.md"
  cp "$H/.claude-accounts/bob/projects/$pa/memory/NOTES.md" "$T/bob-notes.before"
  run_script "ACCOUNT_ROWS=1${TAB}alice@example.com${NL}2${TAB}bob@example.com" -- setup
  assert_rc "setup (warnings are not errors)" 0
  # the folder leaves ~/.claude: moved (not copied) into the store, a link stays behind
  assert_dir "repo-a: the real folder is in the store" "$store/$pa"
  assert_eq "repo-a: moved, not copied (same inode)" "$ia" "$(inode_of "$store/$pa")"
  assert_same_file "repo-a: MEMORY.md intact in the store" "$T/memory-a.before" "$store/$pa/MEMORY.md"
  assert_link_to "repo-a: ~/.claude keeps a link to the store" "$seedp/$pa/memory" "$store/$pa"
  assert_same_file "repo-a: MEMORY.md readable through ~/.claude" "$T/memory-a.before" "$seedp/$pa/memory/MEMORY.md"
  out_line "change line: the move" "  + move $seedp/$pa/memory to $store/$pa"
  out_line "change line: the link left behind" "  + link $seedp/$pa/memory -> $store/$pa"
  assert_dir "repo-b (empty memory dir in ~/.claude): moved too" "$store/$pb"
  assert_link_to "repo-b: ~/.claude links to the store" "$seedp/$pb/memory" "$store/$pb"
  assert_absent "repo-c (no memory dir): nothing in the store" "$store/$pc"
  assert_absent "repo-c: no memory link made in ~/.claude" "$seedp/$pc/memory"
  assert_mode "the store is mode 700" "$store" "drwx------"
  assert_eq "nothing else under ~/.claude added or removed" "$tree" "$( cd "$H" && find .claude .claude.json ! -path '*/memory' ! -path '*/memory/*' | sort )"
  assert_same_file "~/.claude.json byte-identical" "$T/claude.json.seed" "$H/.claude.json"
  assert_same_file "~/.claude/settings.json byte-identical" "$FIX/seed-settings.json" "$H/.claude/settings.json"
  # every account links straight to the store: one hop, never through ~/.claude
  assert_link_to "alice repo-a: empty dir replaced by a link to the store" "$H/.claude-accounts/alice/projects/$pa/memory" "$store/$pa"
  out_has "change line says 'replace empty dir'" "replace empty dir"
  assert_dir "bob repo-a: non-empty dir left alone" "$H/.claude-accounts/bob/projects/$pa/memory"
  assert_same_file "bob's NOTES.md intact" "$T/bob-notes.before" "$H/.claude-accounts/bob/projects/$pa/memory/NOTES.md"
  err_has "warning names bob's path" "$H/.claude-accounts/bob/projects/$pa/memory"
  err_has "warning says left alone" "left alone"
  err_has "warning names the shared folder his files belong in" "$store/$pa"
  assert_file_lacks "warning does not suggest hiding his notes in a .unshared folder" "$T/err" "memory.unshared"
  assert_link_to "alice repo-b linked to the store" "$H/.claude-accounts/alice/projects/$pb/memory" "$store/$pb"
  assert_link_to "bob repo-b linked to the store" "$H/.claude-accounts/bob/projects/$pb/memory" "$store/$pb"
  assert_absent "repo-c (no memory dir) skipped for alice" "$H/.claude-accounts/alice/projects/$pc"
  assert_absent "repo-c skipped for bob" "$H/.claude-accounts/bob/projects/$pc"
  assert_mode "alice/projects/repo-b is mode 700" "$H/.claude-accounts/alice/projects/$pb" "drwx------"
  out_has "summary: Shared memory names the store" "Shared memory: $store/<repo>"
  run_script -- status
  out_line "status: bob's own folder next to the shared one counts as a conflict" "memory: 1 shared, 0 still in ~/.claude, 0 in one account, 1 conflicts"
  # a repo that gains memory later is picked up by --relink: moved, then linked everywhere
  mkdir -p "$seedp/$pd/memory"; printf '# memory d\n' > "$seedp/$pd/memory/MEMORY.md"
  run_script -- --relink
  assert_rc "--relink" 0
  assert_file_has "repo-d moved into the store by --relink" "$store/$pd/MEMORY.md" '# memory d'
  assert_link_to "repo-d: ~/.claude links to the store" "$seedp/$pd/memory" "$store/$pd"
  assert_link_to "alice repo-d linked by --relink" "$H/.claude-accounts/alice/projects/$pd/memory" "$store/$pd"
  assert_link_to "bob repo-d linked by --relink" "$H/.claude-accounts/bob/projects/$pd/memory" "$store/$pd"
  assert_mode "alice/projects/repo-d is mode 700" "$H/.claude-accounts/alice/projects/$pd" "drwx------"
  assert_dir "bob repo-a still a real dir after --relink" "$H/.claude-accounts/bob/projects/$pa/memory"
}

case_T13() { # --rc twice with zsh, then bash, then --rc=FILE
  set_cswap json
  run_script SHELL=/bin/zsh -- --rc
  assert_rc "--rc (zsh)" 0
  assert_file_line "~/.zshrc has the source line" "$H/.zshrc" "$RC_LINE"
  assert_eq "~/.zshrc has exactly one aliases line" "1" "$(count_matches "$H/.zshrc" 'claude-multi/aliases')"
  assert_eq "~/.zshrc line 1 is the seed" "# seeded zshrc" "$(sed -n '1p' "$H/.zshrc")"
  assert_eq "~/.zshrc line 2 is the blank separator" "" "$(sed -n '2p' "$H/.zshrc")"
  assert_eq "~/.zshrc is 3 lines" "3" "$(grep -c '' "$H/.zshrc")"
  cp "$H/.zshrc" "$T/zshrc.1"
  run_script SHELL=/bin/zsh -- --rc
  assert_rc "--rc (zsh) again" 0
  out_line "second --rc says No changes" "No changes — everything was already in place."
  assert_same_file "~/.zshrc unchanged by the second --rc" "$T/zshrc.1" "$H/.zshrc"
  run_script SHELL=/bin/bash -- --rc
  assert_rc "--rc (bash)" 0
  assert_file_line "~/.bashrc has the source line" "$H/.bashrc" "$RC_LINE"
  assert_eq "~/.bashrc has exactly one aliases line" "1" "$(count_matches "$H/.bashrc" 'claude-multi/aliases')"
  assert_same_file "~/.zshrc untouched by the bash run" "$T/zshrc.1" "$H/.zshrc"
  run_script SHELL=/bin/bash -- --rc
  assert_eq "~/.bashrc still exactly one aliases line" "1" "$(count_matches "$H/.bashrc" 'claude-multi/aliases')"
  run_script -- "--rc=$H/custom.rc"
  assert_rc "--rc=FILE" 0
  assert_file_has "rc-file remembers the custom rc" "$H/.claude-multi/rc-file" "$H/custom.rc"
  # ux-4: with the standard rc files gone, status must still find the custom one through rc-file
  mv "$H/.zshrc" "$H/zshrc.aside"; mv "$H/.bashrc" "$H/bashrc.aside"
  run_script -- status
  out_line "status finds the custom rc via rc-file" "rc: sourced from $H/custom.rc"
  mv "$H/zshrc.aside" "$H/.zshrc"; mv "$H/bashrc.aside" "$H/.bashrc"
  assert_file_line "custom rc has the source line" "$H/custom.rc" "$RC_LINE"
  assert_eq "custom rc has exactly one aliases line" "1" "$(count_matches "$H/custom.rc" 'claude-multi/aliases')"
  run_script -- "--rc=$H/custom.rc"
  assert_eq "custom rc still exactly one aliases line" "1" "$(count_matches "$H/custom.rc" 'claude-multi/aliases')"
  # without --rc the rc file is never touched
  rm -f "$H/.bashrc"
  run_script SHELL=/bin/bash -- setup
  assert_absent "setup without --rc does not recreate ~/.bashrc" "$H/.bashrc"
  out_has "summary prints the line to add instead" 'claude-multi/aliases.sh'
  # an unknown $SHELL: the line is printed, nothing appended
  cp "$H/.zshrc" "$T/zshrc.2"
  run_script SHELL=/bin/fish -- --rc
  assert_rc "--rc with SHELL=/bin/fish" 0
  out_has "unknown shell: line printed, not appended" "not appended (unknown shell"
  out_has "unknown shell: the line itself is shown" 'claude-multi/aliases.sh'
  assert_same_file "unknown shell: ~/.zshrc untouched" "$T/zshrc.2" "$H/.zshrc"
  assert_absent "unknown shell: no ~/.bashrc created" "$H/.bashrc"
}

t14_run_shell() { # label shell args… → probe dir $T/p-<label>
  local label=$1; shift
  local P="$T/p-$label"
  mkdir -p "$P"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" P="$P" TERM=dumb "$@" "$(cat "$FIX/t14-driver.sh")" \
    > "$P/shell.out" 2> "$P/shell.err" < /dev/null
  printf '%s\n' "$?" > "$P/shell.rc"
}
t14_assert_shell() { # label
  local L=$1 P="$T/p-$1" shared="$H/.claude-shared" acc="$H/.claude-accounts" unpinned
  unpinned='This terminal: default — ~/.claude (whatever the default login is)'
  assert_eq "[$L] shell ran the driver to the end" "0" "$(cat "$P/shell.rc" 2>/dev/null)"
  assert_eq "[$L] sourcing aliases.sh succeeds" "0" "$(cat "$P/source.rc" 2>/dev/null)"
  assert_file_empty "[$L] sourcing prints nothing on stdout" "$P/source.out"
  assert_file_empty "[$L] sourcing prints nothing on stderr" "$P/source.err"
  assert_eq "[$L] CLAUDE_CONFIG_DIR still unset after sourcing" "<unset>" "$(cat "$P/after-source.cfg" 2>/dev/null)"
  assert_eq "[$L] ANTHROPIC_API_KEY still set after sourcing" "sk-ant-LEAK" "$(cat "$P/after-source.key" 2>/dev/null)"
  # cwho unpinned
  assert_eq "[$L] cwho exits 0" "0" "$(cat "$P/cwho-unpinned.rc" 2>/dev/null)"
  assert_first_line "[$L] cwho unpinned first line" "$P/cwho-unpinned.out" "$unpinned"
  assert_file_has "[$L] cwho notes ANTHROPIC_API_KEY" "$P/cwho-unpinned.out" "ANTHROPIC_API_KEY"
  assert_file_line "[$L] cwho list header" "$P/cwho-unpinned.out" "Accounts (slot · launcher · email · login):"
  assert_eq "[$L] cwho unpinned: no * mark" "0" "$(count_matches "$P/cwho-unpinned.out" '^  \* ')"
  assert_file_matches "[$L] cwho lists alice as logged in" "$P/cwho-unpinned.out" '^  [ *] 1 +claude-alice +alice@example\.com +logged in$'
  assert_file_matches "[$L] cwho lists hans-mail as NOT logged in" "$P/cwho-unpinned.out" '^  [ *] 4 +claude-hans-mail +hans@mail\.test +NOT logged in '
  assert_file_has "[$L] NOT logged in wording" "$P/cwho-unpinned.out" "NOT logged in → run claude-multi login hans-mail"
  # cuse: no argument, unknown
  assert_eq "[$L] cuse without argument exits 2" "2" "$(cat "$P/cuse-noarg.rc" 2>/dev/null)"
  assert_file_empty "[$L] cuse without argument: stdout empty" "$P/cuse-noarg.out"
  assert_file_has "[$L] cuse without argument: usage on stderr" "$P/cuse-noarg.err" "usage: cuse"
  assert_file_has "[$L] cuse without argument: list on stderr" "$P/cuse-noarg.err" "Accounts (slot"
  assert_eq "[$L] cuse nonexistent exits 1" "1" "$(cat "$P/cuse-missing.rc" 2>/dev/null)"
  assert_file_line "[$L] cuse nonexistent message" "$P/cuse-missing.err" "cuse: no account 'nonexistent'"
  assert_file_has "[$L] cuse nonexistent: list on stderr" "$P/cuse-missing.err" "Accounts (slot"
  assert_eq "[$L] cuse nonexistent leaves CLAUDE_CONFIG_DIR unset" "<unset>" "$(cat "$P/cuse-missing.cfg" 2>/dev/null)"
  # cuse by slug
  assert_eq "[$L] cuse hans-mail exits 0" "0" "$(cat "$P/cuse-slug.rc" 2>/dev/null)"
  assert_first_line "[$L] cuse hans-mail line" "$P/cuse-slug.out" "This terminal: hans-mail (hans@mail.test)  CLAUDE_CONFIG_DIR=$acc/hans-mail"
  assert_file_line "[$L] cuse hans-mail: not-logged-in hint" "$P/cuse-slug.out" "  not logged in yet: run  claude-multi login hans-mail"
  assert_file_has "[$L] cuse notes ANTHROPIC_API_KEY" "$P/cuse-slug.out" "ANTHROPIC_API_KEY"
  assert_eq "[$L] cuse exported CLAUDE_CONFIG_DIR" "$acc/hans-mail" "$(cat "$P/cuse-slug.cfg" 2>/dev/null)"
  assert_first_line "[$L] cwho pinned first line" "$P/cwho-pinned.out" "This terminal: hans-mail (hans@mail.test)  CLAUDE_CONFIG_DIR=$acc/hans-mail"
  assert_file_matches "[$L] cwho pinned marks slot 4" "$P/cwho-pinned.out" '^  \* 4 +claude-hans-mail +hans@mail\.test'
  assert_eq "[$L] cwho pinned: exactly one * mark" "1" "$(count_matches "$P/cwho-pinned.out" '^  \* ')"
  # cuse by slot (alice is logged in)
  assert_eq "[$L] cuse 1 exits 0" "0" "$(cat "$P/cuse-slot.rc" 2>/dev/null)"
  assert_first_line "[$L] cuse 1 line" "$P/cuse-slot.out" "This terminal: alice (alice@example.com)  CLAUDE_CONFIG_DIR=$acc/alice"
  assert_file_lacks "[$L] cuse 1: no not-logged-in hint for a logged-in account" "$P/cuse-slot.out" "not logged in"
  assert_eq "[$L] cuse 1 exported CLAUDE_CONFIG_DIR" "$acc/alice" "$(cat "$P/cuse-slot.cfg" 2>/dev/null)"
  # launcher by function
  assert_eq "[$L] claude-hans-acme exits 0" "0" "$(cat "$P/launcher-fn.rc" 2>/dev/null)"
  assert_first_line "[$L] launcher: config dir, KEY=<unset>, flag order, args" "$P/launcher-fn.out" \
    "stub claude CLAUDE_CONFIG_DIR=$acc/hans-acme KEY=<unset> ARGS=--mcp-config $shared/mcp.json --settings $shared/settings.json --print hello"
  assert_eq "[$L] shell CLAUDE_CONFIG_DIR unchanged by the launcher" "$acc/alice" "$(cat "$P/launcher-fn.cfg" 2>/dev/null)"
  assert_eq "[$L] shell ANTHROPIC_API_KEY unchanged by the launcher" "sk-ant-LEAK" "$(cat "$P/launcher-fn.key" 2>/dev/null)"
  assert_file_line "[$L] launcher: AUTH_TOKEN and OAUTH_TOKEN unset too" "$P/launcher-fn.out" "stub env AUTH_TOKEN=<unset> OAUTH=<unset>"
  # launcher by slot alias (eval'd)
  assert_eq "[$L] claude3 alias exits 0" "0" "$(cat "$P/launcher-alias.rc" 2>/dev/null)"
  assert_first_line "[$L] claude3 alias runs the info account" "$P/launcher-alias.out" \
    "stub claude CLAUDE_CONFIG_DIR=$acc/info KEY=<unset> ARGS=--mcp-config $shared/mcp.json --settings $shared/settings.json mcp list"
  # error paths
  assert_eq "[$L] launcher without claude in PATH exits 127" "127" "$(cat "$P/launcher-nobin.rc" 2>/dev/null)"
  assert_eq "[$L] launcher with a missing account dir exits 1" "1" "$(cat "$P/launcher-nodir.rc" 2>/dev/null)"
  assert_file_has "[$L] missing-dir error names the setup script" "$P/launcher-nodir.out" "claude-multi-setup.sh"
  # lookups
  assert_first_line "[$L] _claude_multi_find by slot" "$P/find-slot.out" "4 hans-mail hans@mail.test"
  assert_first_line "[$L] _claude_multi_find by slug" "$P/find-slug.out" "1 alice alice@example.com"
  assert_file_empty "[$L] _claude_multi_find unknown prints nothing" "$P/find-none.out"
  assert_eq "[$L] _claude_multi_accounts prints 4 lines in slot order" "1 alice alice@example.com|2 hans-acme hans@acme.test|3 info info@corp.test|4 hans-mail hans@mail.test|" \
    "$(tr '\n' '|' < "$P/accounts.out" 2>/dev/null)"
  # cuse default
  assert_eq "[$L] cuse default exits 0" "0" "$(cat "$P/cuse-default.rc" 2>/dev/null)"
  assert_first_line "[$L] cuse default line" "$P/cuse-default.out" "This terminal: default (~/.claude)"
  assert_eq "[$L] cuse default unsets CLAUDE_CONFIG_DIR" "<unset>" "$(cat "$P/cuse-default.cfg" 2>/dev/null)"
  assert_first_line "[$L] cwho after cuse default" "$P/cwho-after-default.out" "$unpinned"
  assert_eq "[$L] ANTHROPIC_API_KEY still set at the end" "sk-ant-LEAK" "$(cat "$P/final.key" 2>/dev/null)"
  assert_eq "[$L] cwho/cuse/_claude_multi_find leave no globals (state mark slot slug email)" "mine|mine|mine|mine|mine" "$(cat "$P/globals.out" 2>/dev/null)"
}
case_T14() { # aliases.sh sourced in zsh and in bash
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  if [ ! -f "$H/.claude-multi/aliases.sh" ]; then
    fail "aliases.sh missing; the shell probes cannot run"
    return 0
  fi
  printf '{"oauthAccount":{"emailAddress":"alice@example.com"}}\n' 2>/dev/null > "$H/.claude-accounts/alice/.claude.json"
  if [ -n "$ZSH_BIN" ]; then
    t14_run_shell zsh "$ZSH_BIN" -f -c
    t14_assert_shell zsh
  else
    fail "zsh not installed; zsh probes skipped"
  fi
  if [ -x /bin/bash ]; then
    t14_run_shell bash /bin/bash --norc --noprofile -c
    t14_assert_shell bash
  else
    fail "/bin/bash not found; bash probes skipped"
  fi
  if [ "$RUN_BASH" != /bin/bash ] && [ -x "$RUN_BASH" ]; then
    t14_run_shell bash2 "$RUN_BASH" --norc --noprofile -c
    t14_assert_shell bash2
  fi
}

case_T15() { # remove b@y.test
  set_cswap absent
  run_script -- add a@x.test
  run_script -- add b@y.test --slot 5
  assert_rc "add b@y.test --slot 5" 0
  assert_dir "dir b exists before remove" "$H/.claude-accounts/b"
  run_script -- remove b@y.test
  assert_rc "remove b@y.test" 0
  assert_file_lacks "registry row for b@y.test gone" "$H/.claude-multi/accounts.tsv" "b@y.test"
  assert_registry_row 1 a@x.test a
  assert_file_lacks "launcher claude-b gone" "$H/.claude-multi/aliases.sh" "claude-b"
  assert_file_lacks "alias claude5 gone" "$H/.claude-multi/aliases.sh" "claude5"
  assert_file_matches "launcher claude-a still there" "$H/.claude-multi/aliases.sh" '^claude-a\(\)'
  assert_dir "dir b still exists" "$H/.claude-accounts/b"
  out_has "message names the kept dir" "$H/.claude-accounts/b"
  cp "$H/.claude-multi/accounts.tsv" "$T/registry.after" 2>/dev/null
  run_script -- remove b@y.test
  assert_true "remove of an unregistered email exits cleanly (0 or 1; contract is silent)" test "$RC" = 0 -o "$RC" = 1
  assert_same_file "remove of an unregistered email leaves the registry alone" "$T/registry.after" "$H/.claude-multi/accounts.tsv"
  run_script -- status
  assert_rc "status without cswap" 0
  out_line "cswap not found" "cswap: not found (manual account list)"
  # remove an email that cswap still lists: the row goes, the summary says it will come back
  set_cswap json
  run_script -- setup
  assert_rc "setup with cswap" 0
  assert_registry_row 4 hans@mail.test hans-mail
  run_script -- remove hans@mail.test
  assert_rc "remove hans@mail.test" 0
  assert_file_lacks "registry row for hans@mail.test gone" "$H/.claude-multi/accounts.tsv" "hans@mail.test"
  out_has "remove notes cswap still lists it" "cswap still lists hans@mail.test"
  assert_dir "dir hans-mail still exists" "$H/.claude-accounts/hans-mail"
}

case_T16() { # status before setup, after setup, after a fake login, pinned, unmanaged
  local order_fresh order_setup next1 next2
  set_cswap json
  run_script -- status
  assert_rc "status on a fresh HOME" 0
  assert_file_empty "status prints nothing on stderr" "$T/err"
  order_fresh=$(sed -n 's/^\([a-z]*\):.*/\1/p' "$T/out" | tr '\n' ' ')
  assert_eq "status key order (fresh HOME)" "script version cswap shared aliases settings plugins memory default rc terminal next " "$order_fresh"
  out_line "plugins: nothing registered yet" "plugins: 0 shared, 0 own, 0 pending"
  out_line "memory: no repo has memory yet" "memory: 0 shared, 0 still in ~/.claude, 0 in one account, 0 conflicts"
  out_line "cswap found" "cswap: found at $H/bin/cswap"
  out_line "shared missing" "shared: missing"
  out_line "aliases missing" "aliases: missing"
  out_line "rc not sourced" "rc: not sourced (run --rc)"
  out_line "terminal default" "terminal: default"
  out_matches "next says setup" '^next: .*setup'
  assert_absent "status created nothing (~/.claude-multi)" "$H/.claude-multi"
  assert_absent "status created nothing (~/.claude-accounts)" "$H/.claude-accounts"
  assert_absent "status created nothing (~/.claude-shared)" "$H/.claude-shared"
  run_script -- setup
  assert_rc "setup" 0
  run_script -- status
  assert_rc "status after setup" 0
  order_setup=$(sed -n 's/^\([a-z]*\):.*/\1/p' "$T/out" | tr '\n' ' ')
  assert_eq "status key order (4 accounts)" "script version cswap shared aliases settings plugins memory default rc terminal account account account account next " "$order_setup"
  out_line "plugins: every account linked" "plugins: 4 shared, 0 own, 0 pending"
  assert_true "script: names an existing file" test -f "$(sed -n 's/^script: //p' "$T/out")"
  out_matches "version: has a value" '^version: [^ ]'
  out_line "shared ok" "shared: ok $H/.claude-shared"
  out_line "aliases ok" "aliases: ok $H/.claude-multi/aliases.sh"
  out_line "rc not sourced" "rc: not sourced (run --rc)"
  out_line "terminal default" "terminal: default"
  out_line "account 1" "account: 1 alice alice@example.com not-logged-in"
  out_line "account 2" "account: 2 hans-acme hans@acme.test not-logged-in"
  out_line "account 3" "account: 3 info info@corp.test not-logged-in"
  out_line "account 4" "account: 4 hans-mail hans@mail.test not-logged-in"
  out_has "next: first not-logged-in account" "next: run claude-multi login alice"
  next1=$(sed -n 's/^next: //p' "$T/out")
  printf '{"oauthAccount":{}}\n' 2>/dev/null > "$H/.claude-accounts/alice/.claude.json"
  stamp
  run_script -- status
  assert_rc "status after fake login" 0
  out_line "account 1 now logged-in" "account: 1 alice alice@example.com logged-in"
  next2=$(sed -n 's/^next: //p' "$T/out")
  assert_ne "next: changed after the login" "$next1" "$next2"
  out_has "next: now names hans-acme" "claude-multi login hans-acme"
  run_script "CLAUDE_CONFIG_DIR=$H/.claude-accounts/info" -- status
  out_line "terminal pinned" "terminal: info (info@corp.test)"
  run_script "CLAUDE_CONFIG_DIR=/tmp/elsewhere" -- status
  out_line "terminal unmanaged" "terminal: unmanaged /tmp/elsewhere"
  assert_eq "status wrote nothing" "" "$(newer_than "$T/stamp")"
  run_script -- --version
  assert_rc "--version" 0
  assert_false "--version prints something" test ! -s "$T/out"
}

case_T17() { # v1 registry + v1 aliases.zsh
  set_cswap json
  mkdir -p "$H/.claude-multi"
  printf '# claude-multi: email<TAB>slug. A slug never changes once assigned.\nalice@example.com\tally\nhans@acme.test\thansb\n' > "$H/.claude-multi/accounts.tsv"
  printf '# ~/.claude-multi/aliases.zsh — GENERATED by ~/.claude-multi/claude-multi-setup.sh. Do not edit.\nalias claude1=nothing\n' > "$H/.claude-multi/aliases.zsh"
  printf '# seeded zshrc\n\n%s\n' "$V1_RC_LINE" > "$H/.zshrc"
  cp "$H/.zshrc" "$T/zshrc.v1"
  run_script SHELL=/bin/zsh -- --rc
  assert_rc "setup --rc over a v1 install" 0
  assert_account_dir ally
  assert_account_dir hansb
  assert_account_dir info
  assert_account_dir hans          # `hans` is free: the v1 registry maps hans@acme.test to `hansb`
  assert_absent "no dir 'alice' (v1 slug kept)" "$H/.claude-accounts/alice"
  assert_absent "no dir 'hans-acme' (v1 slug kept)" "$H/.claude-accounts/hans-acme"
  assert_registry_row 1 alice@example.com ally
  assert_registry_row 2 hans@acme.test hansb
  assert_registry_row 3 info@corp.test info
  assert_registry_row 4 hans@mail.test hans
  assert_first_line "accounts.tsv rewritten as v2" "$H/.claude-multi/accounts.tsv" \
    '# claude-multi accounts: slot<TAB>email<TAB>slug. Edit with `claude-multi-setup.sh add|remove`.'
  assert_exists "aliases.sh written" "$H/.claude-multi/aliases.sh"
  assert_file_has "aliases.zsh is a shim sourcing aliases.sh" "$H/.claude-multi/aliases.zsh" "aliases.sh"
  assert_file_lacks "aliases.zsh shim no longer carries the v1 body" "$H/.claude-multi/aliases.zsh" "alias claude1=nothing"
  assert_eq "aliases.zsh shim is one line" "1" "$(grep -c . "$H/.claude-multi/aliases.zsh")"
  if [ -n "$ZSH_BIN" ]; then
    assert_true "zsh -n aliases.zsh shim" "$ZSH_BIN" -n "$H/.claude-multi/aliases.zsh"
    assert_true "sourcing the shim in zsh defines cwho" env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$ZSH_BIN" -f -c '. "$HOME/.claude-multi/aliases.zsh" && cwho'
  fi
  assert_same_file "~/.zshrc untouched: the v1 line satisfies the presence check" "$T/zshrc.v1" "$H/.zshrc"
  assert_eq "~/.zshrc has exactly one aliases line" "1" "$(count_matches "$H/.zshrc" 'claude-multi/aliases')"
  run_script -- status
  out_line "status: rc sourced via the v1 line" "rc: sourced from $H/.zshrc"
  out_line "status: account 1 keeps slug ally" "account: 1 ally alice@example.com not-logged-in"
}

case_T18() { # self-install from a path outside ~/.claude-multi
  local inst="$H/.claude-multi/claude-multi-setup.sh"
  set_cswap json
  run_script -- setup
  assert_rc "setup from $SCRIPT" 0
  assert_exists "self-installed copy exists" "$inst"
  assert_same_file "installed copy identical to the script" "$SCRIPT" "$inst"
  assert_mode "installed copy is mode 755" "$inst" "-rwxr-xr-x"
  out_has "change line reports the install" "install script to $inst"
  stamp
  run_script -- setup
  out_line "re-run from the repo path: No changes" "No changes — everything was already in place."
  assert_eq "installed copy not rewritten" "" "$(find "$inst" -newer "$T/stamp" 2>/dev/null)"
  # the installed copy runs, and does not try to install over itself
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" TMPDIR="$T/tmp" SHELL=/bin/zsh "$RUN_BASH" "$inst" setup > "$T/out" 2> "$T/err" < /dev/null
  RC=$?
  assert_rc "running the installed copy" 0
  out_lacks "installed copy prints no install line" "install script to"
  out_line "installed copy: No changes" "No changes — everything was already in place."
  # fed on stdin ($0 = bash): must warn, never copy the bash binary over the installed script
  stamp
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" TMPDIR="$T/tmp" SHELL=/bin/zsh "$RUN_BASH" -s -- setup --no-input < "$SCRIPT" > "$T/out" 2> "$T/err"
  RC=$?
  assert_rc "stdin-fed run" 0
  out_lacks "stdin-fed run prints no install line" "install script to"
  err_has "stdin-fed run warns instead of installing" "not installed to $inst"
  assert_same_file "stdin-fed run left the installed copy identical to the script" "$SCRIPT" "$inst"
  assert_eq "stdin-fed run rewrote nothing" "" "$(newer_than "$T/stamp")"
  run_script -- --help
  assert_rc "--help" 0
}

# ---------- v1.1 (§12) helpers ----------
STUB_LOG=""   # $H/stub-claude.log — one `auth-login …` / `auth-status …` line per stub call
login_lines()  { grep -c '^auth-login ' "$STUB_LOG" 2>/dev/null || true; }
status_lines() { grep -c '^auth-status ' "$STUB_LOG" 2>/dev/null || true; }
login_line_n() { grep '^auth-login ' "$STUB_LOG" 2>/dev/null | sed -n "${1}p"; }
expected_login_line() { # slug email → the exact stub line a correct `login` produces
  printf 'auth-login CLAUDE_CONFIG_DIR=%s KEY=<unset> TOKEN1=<unset> TOKEN2=<unset> ARGS=auth login --email %s\n' "$H/.claude-accounts/$1" "$2"
}
mark_logged_in() { # slug email → heuristic (.claude.json) AND verified (stub marker) both say logged in
  printf '{"oauthAccount":{"emailAddress":"%s"}}\n' "$2" > "$H/.claude-accounts/$1/.claude.json"
  printf '%s\n' "$2" > "$H/.claude-accounts/$1/.stub-logged-in"
}
write_answers() { # line… → $T/answers (one line each; the CLAUDE_MULTI_INPUT file)
  : > "$T/answers"
  while [ $# -gt 0 ]; do printf '%s\n' "$1" >> "$T/answers"; shift; done
}
outerr_has()   { if grep -qF -- "$2" "$T/out" "$T/err" 2>/dev/null; then ok "$1"; else fail "$1 (no '$2' on stdout or stderr)"; fi; }
outerr_lacks() { if grep -qF -- "$2" "$T/out" "$T/err" 2>/dev/null; then fail "$1 (found '$2' on stdout/stderr)"; else ok "$1"; fi; }
hide_claude()    { mv "$H/bin/claude" "$H/bin/claude.hidden"; }
restore_claude() { mv "$H/bin/claude.hidden" "$H/bin/claude"; }

t19_run_shell() { # label shell args… → probe dir $T/q-<label>
  local label=$1; shift
  local P="$T/q-$label"
  mkdir -p "$P"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" P="$P" TERM=dumb TMPDIR="$T/tmp" "$@" "$(cat "$FIX/t19-driver.sh")" \
    > "$P/shell.out" 2> "$P/shell.err" < /dev/null
  printf '%s\n' "$?" > "$P/shell.rc"
}
t19_assert_shell() { # label
  local L=$1 P="$T/q-$1" acc="$H/.claude-accounts"
  assert_eq "[$L] shell ran the driver to the end" "0" "$(cat "$P/shell.rc" 2>/dev/null)"
  assert_eq "[$L] sourcing aliases.sh succeeds" "0" "$(cat "$P/source.rc" 2>/dev/null)"
  assert_eq "[$L] sourcing sets no CLAUDE_CONFIG_DIR" "<unset>" "$(cat "$P/after-source.cfg" 2>/dev/null)"
  assert_eq "[$L] sourcing sets no CLAUDE_MULTI_ACCOUNT" "<unset>" "$(cat "$P/after-source.acct" 2>/dev/null)"
  assert_file_has "[$L] claude-multi is a shell function" "$P/type.out" "function"
  # who ≡ cwho
  assert_eq "[$L] claude-multi who exits 0" "0" "$(cat "$P/who.rc" 2>/dev/null)"
  assert_same_file "[$L] claude-multi who ≡ cwho (unpinned)" "$P/cwho.out" "$P/who.out"
  assert_file_line "[$L] claude-multi who lists the accounts" "$P/who.out" "Accounts (slot · launcher · email · login):"
  # use <slug> exports both variables
  assert_eq "[$L] claude-multi use info exits 0" "0" "$(cat "$P/use.rc" 2>/dev/null)"
  assert_first_line "[$L] claude-multi use info line (≡ cuse)" "$P/use.out" "This terminal: info (info@corp.test)  CLAUDE_CONFIG_DIR=$acc/info"
  assert_eq "[$L] use info: CLAUDE_CONFIG_DIR set" "$acc/info" "$(cat "$P/use.cfg" 2>/dev/null)"
  assert_eq "[$L] use info: CLAUDE_MULTI_ACCOUNT=info" "info" "$(cat "$P/use.acct" 2>/dev/null)"
  assert_eq "[$L] use info: both variables EXPORTED (seen by a child sh)" "$acc/info|info" "$(cat "$P/use.exported" 2>/dev/null)"
  # §20: the exit hint of plain `claude` names the launcher of the pinned account
  assert_eq "[$L] sourcing sets no resume-hint command" "stub hint=<unset>" "$(cat "$P/after-source.hint" 2>/dev/null)"
  assert_eq "[$L] use info: plain claude hints claude-info" "stub hint=claude-info" "$(cat "$P/use.hint" 2>/dev/null)"
  assert_file_line "[$L] pinned to info, another launcher hints its own name" "$P/other-launcher.out" "stub hint=claude-hans-mail"
  assert_eq "[$L] use default: the resume-hint command is unset" "stub hint=<unset>" "$(cat "$P/default.hint" 2>/dev/null)"
  assert_same_file "[$L] claude-multi who ≡ cwho (pinned)" "$P/cwho-pinned.out" "$P/who-pinned.out"
  assert_first_line "[$L] who pinned first line" "$P/who-pinned.out" "This terminal: info (info@corp.test)  CLAUDE_CONFIG_DIR=$acc/info"
  # status passthrough ≡ the script's own status (same pinned terminal, same install path)
  assert_eq "[$L] claude-multi status exits 0" "0" "$(cat "$P/status.rc" 2>/dev/null)"
  assert_same_file "[$L] claude-multi status ≡ script status" "$P/status-direct.out" "$P/status.out"
  assert_file_line "[$L] status via umbrella sees the pinned terminal" "$P/status.out" "terminal: info (info@corp.test)"
  # use default unsets both
  assert_eq "[$L] claude-multi use default exits 0" "0" "$(cat "$P/default.rc" 2>/dev/null)"
  assert_first_line "[$L] use default line" "$P/default.out" "This terminal: default (~/.claude)"
  assert_eq "[$L] use default: CLAUDE_CONFIG_DIR unset" "<unset>" "$(cat "$P/default.cfg" 2>/dev/null)"
  assert_eq "[$L] use default: CLAUDE_MULTI_ACCOUNT unset" "<unset>" "$(cat "$P/default.acct" 2>/dev/null)"
  assert_eq "[$L] use default: neither variable reaches a child sh" "<unset>|<unset>" "$(cat "$P/default.exported" 2>/dev/null)"
  # cuse itself carries CLAUDE_MULTI_ACCOUNT (§12.1)
  assert_eq "[$L] cuse hans-mail exits 0" "0" "$(cat "$P/cuse.rc" 2>/dev/null)"
  assert_eq "[$L] cuse hans-mail exports CLAUDE_MULTI_ACCOUNT" "$acc/hans-mail|hans-mail" "$(cat "$P/cuse.exported" 2>/dev/null)"
  assert_eq "[$L] cuse default unsets CLAUDE_MULTI_ACCOUNT" "<unset>" "$(cat "$P/cuse-default.acct" 2>/dev/null)"
  assert_eq "[$L] cuse default unsets CLAUDE_CONFIG_DIR" "<unset>" "$(cat "$P/cuse-default.cfg" 2>/dev/null)"
  assert_eq "[$L] claude-multi use nonexistent exits 1" "1" "$(cat "$P/use-missing.rc" 2>/dev/null)"
  assert_file_line "[$L] use nonexistent: cuse's message" "$P/use-missing.err" "cuse: no account 'nonexistent'"
  assert_eq "[$L] use nonexistent leaves CLAUDE_MULTI_ACCOUNT unset" "<unset>" "$(cat "$P/use-missing.acct" 2>/dev/null)"
  # help
  assert_eq "[$L] claude-multi help exits 0" "0" "$(cat "$P/help.rc" 2>/dev/null)"
  assert_file_empty "[$L] help prints nothing on stderr" "$P/help.err"
  assert_file_matches "[$L] help: verb table has use" "$P/help.out" '(^|[^a-z-])use([^a-z-]|$)'
  assert_file_has "[$L] help: use names the resume-hint variable (§20)" "$P/help.out" "CLAUDE_CODE_RESUME_HINT_COMMAND"
  assert_file_matches "[$L] help: verb table has who" "$P/help.out" '(^|[^a-z-])who([^a-z-]|$)'
  assert_file_matches "[$L] help: verb table has login" "$P/help.out" '(^|[^a-z-])login([^a-z-]|$)'
  assert_file_matches "[$L] help: verb table has update" "$P/help.out" '(^|[^a-z-])update([^a-z-]|$)'
  assert_file_matches "[$L] help: verb table has status" "$P/help.out" '(^|[^a-z-])status([^a-z-]|$)'
  assert_file_matches "[$L] help: verb table has relink" "$P/help.out" '(^|[^a-z-])relink([^a-z-]|$)'
  assert_eq "[$L] claude-multi without argument exits 0" "0" "$(cat "$P/noarg.rc" 2>/dev/null)"
  assert_same_file "[$L] no argument prints the same table as help" "$P/help.out" "$P/noarg.out"
  assert_eq "[$L] claude-multi --help exits 0" "0" "$(cat "$P/dashhelp.rc" 2>/dev/null)"
  assert_same_file "[$L] --help prints the same table as help" "$P/help.out" "$P/dashhelp.out"
  # relink → setup --relink; --dry-run passes through
  assert_eq "[$L] claude-multi relink exits 0" "0" "$(cat "$P/relink.rc" 2>/dev/null)"
  assert_file_matches "[$L] relink reached the script (No changes / Done)" "$P/relink.out" '^(No changes|Done)'
  assert_file_lacks "[$L] relink ran no full setup (no summary)" "$P/relink.out" "Accounts (source:"
  assert_link_to "[$L] relink restored info/skills" "$acc/info/skills" "$H/.claude-shared/skills"
  assert_eq "[$L] claude-multi --dry-run exits 0" "0" "$(cat "$P/dryrun.rc" 2>/dev/null)"
  assert_file_has "[$L] --dry-run passed through verbatim" "$P/dryrun.out" "dry-run"
  assert_eq "[$L] claude-multi --version exits 0" "0" "$(cat "$P/version.rc" 2>/dev/null)"
  assert_eq "[$L] --version via the umbrella prints the script's version" "$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$SCRIPT" | head -n 1)" "$(cat "$P/version.out" 2>/dev/null)"
  assert_eq "[$L] CLAUDE_CONFIG_DIR unset at the end" "<unset>" "$(cat "$P/final.cfg" 2>/dev/null)"
  assert_eq "[$L] CLAUDE_MULTI_ACCOUNT unset at the end" "<unset>" "$(cat "$P/final.acct" 2>/dev/null)"
}
case_T19() { # `claude-multi` umbrella + CLAUDE_MULTI_ACCOUNT in zsh and bash
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  if [ ! -f "$H/.claude-multi/aliases.sh" ]; then
    fail "aliases.sh missing; the shell probes cannot run"
    return 0
  fi
  assert_file_matches "aliases.sh defines claude-multi()" "$H/.claude-multi/aliases.sh" '^claude-multi\(\)'
  printf '{"oauthAccount":{"emailAddress":"alice@example.com"}}\n' > "$H/.claude-accounts/alice/.claude.json"
  if [ -n "$ZSH_BIN" ]; then
    t19_run_shell zsh "$ZSH_BIN" -f -c
    t19_assert_shell zsh
  else
    fail "zsh not installed; zsh probes skipped"
  fi
  if [ -x /bin/bash ]; then
    t19_run_shell bash /bin/bash --norc --noprofile -c
    t19_assert_shell bash
  else
    fail "/bin/bash not found; bash probes skipped"
  fi
  if [ "$RUN_BASH" != /bin/bash ] && [ -x "$RUN_BASH" ]; then
    t19_run_shell bash2 "$RUN_BASH" --norc --noprofile -c
    t19_assert_shell bash2
  fi
}

case_T20() { # `login` against the stub claude
  local acc="$H/.claude-accounts"
  STUB_LOG="$H/stub-claude.log"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  write_answers   # an empty CLAUDE_MULTI_INPUT file: satisfies the terminal check (§12.4) without a tty
  # login <slug>: the three credential variables are set in the caller and must not reach the stub
  run_script "CLAUDE_MULTI_INPUT=$T/answers" ANTHROPIC_API_KEY=sk-ant-LEAK ANTHROPIC_AUTH_TOKEN=tok-LEAK CLAUDE_CODE_OAUTH_TOKEN=oauth-LEAK -- login info
  assert_rc "login info" 0
  assert_eq "login info: exactly one auth login call" "1" "$(login_lines)"
  assert_eq "login info: auth login --email under the info dir, credentials unset" "$(expected_login_line info info@corp.test)" "$(login_line_n 1)"
  assert_exists "login info: the stub recorded the login in the info dir" "$acc/info/.stub-logged-in"
  assert_true "login info: auth status consulted afterwards" test "$(status_lines)" -ge 1
  out_has "login info reports 'logged in as info@corp.test'" "logged in as info@corp.test"
  assert_file_lacks "no token printed on stdout" "$T/out" LEAK
  assert_file_lacks "no token printed on stderr" "$T/err" LEAK
  assert_file_lacks "matching email: no 'logged in as … expected' warning" "$T/err" "warning: logged in as"
  # login <slot> and login <email> resolve too
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login 4
  assert_rc "login 4" 0
  assert_eq "login 4 resolved to hans-mail" "$(expected_login_line hans-mail hans@mail.test)" "$(login_line_n 2)"
  out_has "login 4 reports 'logged in as hans@mail.test'" "logged in as hans@mail.test"
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login hans@mail.test
  assert_rc "login hans@mail.test" 0
  assert_eq "login <email> resolved to hans-mail" "$(expected_login_line hans-mail hans@mail.test)" "$(login_line_n 3)"
  assert_eq "three logins so far" "3" "$(login_lines)"
  # unknown account
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login nonexistent
  assert_rc "login nonexistent" 1
  err_has "login nonexistent: error line" "error: no account 'nonexistent'"
  outerr_has "login nonexistent: the account list follows" "alice"
  assert_eq "login nonexistent: no auth login call" "3" "$(login_lines)"
  # no terminal
  run_script -- login info --no-input
  assert_rc "login --no-input" 2
  err_has "login --no-input: the message" "login opens a browser and needs a terminal"
  err_has "login --no-input: names claude-multi login" "claude-multi login"
  assert_eq "login --no-input: no auth login call" "3" "$(login_lines)"
  # a dry-run prints the plan without a terminal (no hook, stdin not a tty) and runs nothing
  run_script -- login --all --dry-run
  assert_rc "login --all --dry-run without a terminal" 0
  out_has "dry-run lists the pending login" "[dry-run] would run claude auth login --email"
  assert_eq "dry-run: no auth login call" "3" "$(login_lines)"
  # claude not in PATH
  hide_claude
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login info
  assert_rc "login without claude in PATH" 1
  err_matches "login without claude: 'error: ' names claude" '^error: .*claude'
  restore_claude
  # --all: only the not-logged-in accounts, in slot order
  rm -f "$STUB_LOG" "$acc"/*/.stub-logged-in
  mark_logged_in alice alice@example.com
  mark_logged_in info info@corp.test
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login --all
  assert_rc "login --all" 0
  assert_eq "login --all: exactly two logins" "2" "$(login_lines)"
  assert_eq "login --all: first hans-acme (slot 2)" "$(expected_login_line hans-acme hans@acme.test)" "$(login_line_n 1)"
  assert_eq "login --all: then hans-mail (slot 4)" "$(expected_login_line hans-mail hans@mail.test)" "$(login_line_n 2)"
  assert_file_lacks "login --all skipped alice (logged in)" "$STUB_LOG" "alice@example.com"
  assert_file_lacks "login --all skipped info (logged in)" "$STUB_LOG" "info@corp.test"
  out_has "login --all reports hans@acme.test" "logged in as hans@acme.test"
  out_has "login --all reports hans@mail.test" "logged in as hans@mail.test"
  # --all takes the VERIFIED state: alice keeps her oauthAccount (heuristic: logged in) but loses the stub marker
  # (verified: not) → attempted; hans-acme has the marker only (heuristic: not, verified: logged in) → skipped
  rm -f "$STUB_LOG" "$acc/alice/.stub-logged-in"
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login --all
  assert_rc "login --all (stale oauthAccount)" 0
  assert_eq "login --all: exactly one login (alice)" "1" "$(login_lines)"
  assert_eq "login --all: alice attempted despite her oauthAccount" "$(expected_login_line alice alice@example.com)" "$(login_line_n 1)"
  out_line "login --all: hans-acme skipped on its verified state" "account: 2 hans-acme hans@acme.test logged-in (verified)"
  assert_file_lacks "login --all: hans-acme not attempted" "$STUB_LOG" "auth login --email hans@acme.test"
  # a failing login
  rm -f "$STUB_LOG" "$acc"/*/.stub-logged-in
  : > "$H/stub-login-fails"
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login info
  assert_rc "login info with a failing stub" 1
  outerr_has "failing login: 'login did not complete for info@corp.test'" "login did not complete for info@corp.test"
  assert_absent "failing login: no marker left" "$acc/info/.stub-logged-in"
  # --all stops at the first failure
  rm -f "$STUB_LOG"
  run_script "CLAUDE_MULTI_INPUT=$T/answers" -- login --all
  assert_rc "login --all with a failing stub" 1
  assert_eq "login --all stopped at the first failure (one attempt)" "1" "$(login_lines)"
  assert_eq "login --all: the attempt was alice (slot 1; her stale oauthAccount does not skip her)" "$(expected_login_line alice alice@example.com)" "$(login_line_n 1)"
  outerr_has "login --all: 'login did not complete for alice@example.com'" "login did not complete for alice@example.com"
  outerr_lacks "login --all: hans-acme never reached" "Logging in to hans@acme.test"
  rm -f "$H/stub-login-fails"
  # the CLI reports a different email than the one asked for: logged in, with the §12.2 warning
  rm -f "$STUB_LOG"
  run_script "CLAUDE_MULTI_INPUT=$T/answers" STUB_LOGIN_AS=other@x.test -- login info
  assert_rc "login info (stub logs in as another email)" 0
  out_has "mismatch: still 'logged in as info@corp.test'" "logged in as info@corp.test"
  err_has "mismatch: the warning names both emails" "warning: logged in as other@x.test, expected info@corp.test"
  assert_seed_untouched
}

case_T21() { # status --verify
  local acc="$H/.claude-accounts" order slug
  STUB_LOG="$H/stub-claude.log"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  # alice: heuristic says logged in (oauthAccount), the stub says not; info: the stub says logged in, no .claude.json
  printf '{"oauthAccount":{"emailAddress":"alice@example.com"}}\n' > "$acc/alice/.claude.json"
  printf 'info@corp.test\n' > "$acc/info/.stub-logged-in"
  stamp
  run_script -- status --verify
  assert_rc "status --verify" 0
  order=$(sed -n 's/^\([a-z]*\):.*/\1/p' "$T/out" | tr '\n' ' ')
  assert_eq "status --verify key order" "script version cswap shared aliases settings plugins memory default rc terminal account account account account next " "$order"
  out_line "verified: alice NOT logged in (heuristic overruled)" "account: 1 alice alice@example.com not-logged-in (verified)"
  out_line "verified: hans-acme not logged in" "account: 2 hans-acme hans@acme.test not-logged-in (verified)"
  out_line "verified: info logged in (marker only)" "account: 3 info info@corp.test logged-in (verified)"
  out_line "verified: hans-mail not logged in" "account: 4 hans-mail hans@mail.test not-logged-in (verified)"
  out_has "next: names the first verified-missing account (alice)" "claude-multi login alice"
  assert_eq "auth status ran once per account" "4" "$(status_lines)"
  assert_file_has "auth status ran under the alice dir" "$STUB_LOG" "auth-status CLAUDE_CONFIG_DIR=$acc/alice"
  assert_file_has "auth status ran under the hans-mail dir" "$STUB_LOG" "auth-status CLAUDE_CONFIG_DIR=$acc/hans-mail"
  assert_eq "status --verify never calls auth login" "0" "$(login_lines)"
  assert_eq "status --verify wrote nothing (but the stub's own log)" "" "$(newer_than "$T/stamp" | grep -v -x -e "$H" -e "$STUB_LOG")"
  assert_file_empty "status --verify: nothing on stderr" "$T/err"
  # plain status keeps the heuristic
  run_script -- status
  assert_rc "status (plain)" 0
  out_line "plain status: alice logged-in (heuristic)" "account: 1 alice alice@example.com logged-in"
  out_line "plain status: info not-logged-in (heuristic)" "account: 3 info info@corp.test not-logged-in"
  out_lacks "plain status: no '(verified)'" "(verified)"
  assert_eq "plain status never runs auth status" "4" "$(status_lines)"
  # --verify without claude in PATH: heuristic states + warning
  hide_claude
  run_script -- status --verify
  assert_rc "status --verify without claude" 0
  out_line "no claude: alice heuristic logged-in" "account: 1 alice alice@example.com logged-in"
  out_line "no claude: info heuristic not-logged-in" "account: 3 info info@corp.test not-logged-in"
  out_lacks "no claude: no '(verified)'" "(verified)"
  err_has "no claude: the warning" "warning: claude not in PATH"
  err_has "no claude: warning names the heuristic" ".claude.json heuristic"
  restore_claude
  # a registered account whose dir is gone: `claude auth status` would create it (mode 755) just to say "no login"
  rm -f "$STUB_LOG"
  rm -rf "$acc/hans-mail"
  run_script -- status --verify
  assert_rc "status --verify with a missing account dir" 0
  out_line "missing dir: hans-mail not-logged-in (verified)" "account: 4 hans-mail hans@mail.test not-logged-in (verified)"
  assert_absent "missing dir: status --verify did not create it" "$acc/hans-mail"
  assert_eq "missing dir: auth status ran for the three existing dirs only" "3" "$(status_lines)"
  assert_file_lacks "missing dir: auth status never ran under hans-mail" "$STUB_LOG" "CLAUDE_CONFIG_DIR=$acc/hans-mail"
  # the next: hint reads the STATE field: an account whose slug/email is 'not-logged-in' is not "the first missing one"
  run_script -- add not-logged-in@x.test
  assert_rc "add not-logged-in@x.test" 0
  assert_dir "add: dir not-logged-in exists" "$acc/not-logged-in"
  for slug in alice hans-acme info hans-mail not-logged-in; do
    mkdir -p "$acc/$slug" && printf '{"oauthAccount":{"emailAddress":"x"}}\n' > "$acc/$slug/.claude.json"
  done
  run_script -- status
  assert_rc "status with every account logged in (heuristic)" 0
  out_line "slug not-logged-in: its line ends in logged-in" "account: 5 not-logged-in not-logged-in@x.test logged-in"
  out_line "slug not-logged-in: next says all accounts logged in" "next: all accounts logged in"
  assert_seed_untouched
}

case_T22() { # interactive offers (rc line, logins) driven by CLAUDE_MULTI_INPUT
  local acc="$H/.claude-accounts"
  STUB_LOG="$H/stub-claude.log"
  set_cswap json
  # --dry-run asks nothing and writes nothing, even with every answer a yes
  write_answers y y y y y
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- --dry-run
  assert_rc "--dry-run" 0
  outerr_lacks "--dry-run: no rc offer" "Append the source line"
  outerr_lacks "--dry-run: no login offer" "now? [Y/n]"
  assert_same_file "--dry-run: ~/.zshrc untouched" "$T/zshrc.seed" "$H/.zshrc"
  assert_absent "--dry-run: nothing created" "$H/.claude-multi"
  assert_absent "--dry-run: no login ran" "$STUB_LOG"
  # --no-input asks nothing (setup still runs)
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- setup --no-input
  assert_rc "setup --no-input" 0
  assert_dir "--no-input: setup ran (dir alice)" "$acc/alice"
  outerr_lacks "--no-input: no rc offer" "Append the source line"
  outerr_lacks "--no-input: no login offer" "now? [Y/n]"
  assert_same_file "--no-input: ~/.zshrc untouched" "$T/zshrc.seed" "$H/.zshrc"
  assert_absent "--no-input: no rc-file" "$H/.claude-multi/rc-file"
  assert_absent "--no-input: no login ran" "$STUB_LOG"
  out_has "--no-input: the source line is printed instead" 'claude-multi/aliases.sh'
  out_has "--no-input: the summary says the rc file was NOT touched" "rc file: NOT touched"
  # every answer 'n': asked, nothing done
  write_answers n n n n n
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- setup
  assert_rc "setup, all answers n" 0
  out_has "all-n: the summary defers to the offer instead of 'add it by hand'" "rc file: not sourced yet (asked below)"
  outerr_lacks "all-n: the summary does not also say NOT touched" "rc file: NOT touched"
  outerr_has "all-n: the rc offer names ~/.zshrc" "Append the source line to $H/.zshrc? [y/N]"
  outerr_has "all-n: the login offer for alice" "Log in to alice@example.com now? [Y/n]"
  outerr_has "all-n: the login offer for hans-mail (every account asked)" "Log in to hans@mail.test now? [Y/n]"
  assert_same_file "all-n: ~/.zshrc untouched" "$T/zshrc.seed" "$H/.zshrc"
  assert_absent "all-n: no rc-file" "$H/.claude-multi/rc-file"
  assert_absent "all-n: no login ran" "$STUB_LOG"
  assert_absent "all-n: no ~/.bashrc" "$H/.bashrc"
  # y (rc), n alice, y hans-acme, n info, EOF → hans-mail never asked
  write_answers y n y n
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- setup
  assert_rc "setup, y n y n" 0
  assert_file_line "y: ~/.zshrc has the source line" "$H/.zshrc" "$RC_LINE"
  assert_eq "y: ~/.zshrc has exactly one aliases line" "1" "$(count_matches "$H/.zshrc" 'claude-multi/aliases')"
  assert_eq "y: ~/.zshrc is seed + blank + line" "3" "$(grep -c '' "$H/.zshrc")"
  assert_file_has "y: rc-file remembers ~/.zshrc" "$H/.claude-multi/rc-file" "$H/.zshrc"
  assert_eq "logins: exactly one ran" "1" "$(login_lines)"
  assert_eq "logins: it was hans-acme" "$(expected_login_line hans-acme hans@acme.test)" "$(login_line_n 1)"
  out_has "logins: reported 'logged in as hans@acme.test'" "logged in as hans@acme.test"
  assert_absent "logins: hans-mail never reached (EOF)" "$acc/hans-mail/.stub-logged-in"
  assert_absent "n: alice has no marker" "$acc/alice/.stub-logged-in"
  assert_absent "n: info has no marker" "$acc/info/.stub-logged-in"
  cp "$H/.zshrc" "$T/zshrc.1"
  # rc line present → no rc offer; hans-acme logged in (both heuristic + verified) → not offered
  mark_logged_in hans-acme hans@acme.test
  write_answers y
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- setup
  assert_rc "setup, rc present, one y" 0
  outerr_lacks "rc present: no rc offer" "Append the source line"
  assert_same_file "rc present: ~/.zshrc unchanged" "$T/zshrc.1" "$H/.zshrc"
  outerr_lacks "logged-in account not offered" "Log in to hans@acme.test now?"
  assert_eq "second round: one more login" "2" "$(login_lines)"
  assert_eq "second round: alice (slot 1) first" "$(expected_login_line alice alice@example.com)" "$(login_line_n 2)"
  outerr_lacks "second round: EOF stopped before hans-mail" "Log in to hans@mail.test now?"
  # the offers follow `add` too: info n, hans-mail y, the new account → EOF
  mark_logged_in alice alice@example.com
  write_answers n y
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- add e@x.test
  assert_rc "add e@x.test" 0
  assert_dir "add: dir e exists" "$acc/e"
  outerr_has "add: info offered" "Log in to info@corp.test now? [Y/n]"
  assert_eq "add: one more login" "3" "$(login_lines)"
  assert_eq "add: it was hans-mail" "$(expected_login_line hans-mail hans@mail.test)" "$(login_line_n 3)"
  assert_absent "add: info skipped (n)" "$acc/info/.stub-logged-in"
  assert_absent "add: e never reached (EOF)" "$acc/e/.stub-logged-in"
  assert_same_file "add: ~/.zshrc unchanged" "$T/zshrc.1" "$H/.zshrc"
  # --relink asks nothing
  write_answers y y y y y
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- --relink
  assert_rc "--relink" 0
  outerr_lacks "--relink: no login offer" "now? [Y/n]"
  assert_eq "--relink: no login ran" "3" "$(login_lines)"
  # a login that fails inside the offers: the next account is still offered (§12.4 is per account), setup exits 0
  # (the offers read the .claude.json heuristic, so hans-mail — stub marker only — is offered again)
  : > "$H/stub-login-fails"
  write_answers y y y
  run_script "CLAUDE_MULTI_INPUT=$T/answers" SHELL=/bin/zsh -- setup
  assert_rc "setup, y y y with a failing stub" 0
  assert_eq "failing offers: all three accepted logins were attempted" "6" "$(login_lines)"
  assert_eq "failing offers: info first" "$(expected_login_line info info@corp.test)" "$(login_line_n 4)"
  assert_eq "failing offers: then hans-mail (offered after the failure)" "$(expected_login_line hans-mail hans@mail.test)" "$(login_line_n 5)"
  assert_eq "failing offers: then e" "$(expected_login_line e e@x.test)" "$(login_line_n 6)"
  outerr_has "failing offers: 'login did not complete for info@corp.test'" "login did not complete for info@corp.test"
  outerr_has "failing offers: e still offered" "Log in to e@x.test now? [Y/n]"
  outerr_has "failing offers: the note names the per-account command" "login info"
  outerr_lacks "failing offers: no false 'skipping the remaining logins'" "skipping the remaining logins"
  rm -f "$H/stub-login-fails"
  assert_seed_untouched
}

case_T23() { # update through a stub curl serving CLAUDE_MULTI_UPDATE_URL=file://…
  local inst="$H/.claude-multi/claude-multi-setup.sh" old
  cp "$FIX/curl" "$H/bin/curl"; chmod 755 "$H/bin/curl"
  old=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$SCRIPT" | head -n 1)
  # the "newer" script: the script under test with its VERSION line bumped (no sed -i: BSD/GNU differ)
  sed 's/^VERSION=.*/VERSION="9.9.9"/' "$SCRIPT" > "$T/newer.sh"
  sed 's/^VERSION=.*/VERSION="9.9.10"/' "$SCRIPT" > "$T/newer2.sh"
  printf 'hello, not a script\n' > "$T/bogus.txt"
  printf '#!/usr/bin/env bash\nSCRIPT_NAME="claude-multi-setup.sh"\nif then fi\n' > "$T/broken.sh"
  # everything but the final `main "$@"`: the SCRIPT_NAME line is there and bash -n passes, yet it would run nothing
  head -n "$(( $(grep -c '' "$T/newer.sh") - 1 ))" "$T/newer.sh" > "$T/trunc.sh"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  assert_same_file "installed copy is the script under test" "$SCRIPT" "$inst"
  # a newer file installs, then setup runs
  stamp
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/newer.sh" -- update
  assert_rc "update (newer)" 0
  out_has "update reports <old> → <new>" "update $inst $old → 9.9.9"
  assert_same_file "installed copy is now the newer file" "$T/newer.sh" "$inst"
  assert_mode "installed copy is mode 755" "$inst" "-rwxr-xr-x"
  assert_file_has "stub curl was asked for the hook URL" "$H/stub-curl.log" "file://$T/newer.sh"
  out_has "setup ran after the install (summary present)" "Accounts (source:"
  assert_file_has "aliases.sh regenerated by the new script" "$H/.claude-multi/aliases.sh" "9.9.9"
  assert_eq "no claude-multi* temp files left under TMPDIR" "" "$(find "$T/tmp" -name 'claude-multi*' 2>/dev/null)"
  assert_file_lacks "update did not print a dry-run line" "$T/out" "[dry-run]"
  out_has "update tells the terminal to reload aliases.sh" "reload the launchers in this terminal: . $H/.claude-multi/aliases.sh"
  # the same file again: already up to date, nothing rewritten
  stamp
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/newer.sh" -- update
  assert_rc "update (same)" 0
  out_has "second update says already up to date" "already up to date (9.9.9)"
  assert_eq "second update rewrote nothing under HOME" "" "$(newer_than "$T/stamp" | grep -v -x -e "$H" -e "$H/stub-curl.log")"
  assert_same_file "installed copy untouched" "$T/newer.sh" "$inst"
  # a non-script download is refused
  stamp
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/bogus.txt" -- update
  assert_rc "update (not a script)" 1
  err_has "refusal message" "error: downloaded file is not claude-multi-setup.sh; installed copy untouched"
  assert_same_file "installed copy byte-identical after the refusal" "$T/newer.sh" "$inst"
  assert_eq "refusal rewrote nothing under HOME" "" "$(newer_than "$T/stamp" | grep -v -x -e "$H" -e "$H/stub-curl.log")"
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/broken.sh" -- update
  assert_rc "update (SCRIPT_NAME line but bash -n fails)" 1
  err_has "broken download refused too" "error: downloaded file is not claude-multi-setup.sh; installed copy untouched"
  assert_same_file "installed copy byte-identical after the broken download" "$T/newer.sh" "$inst"
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/trunc.sh" -- update
  assert_rc "update (truncated before main)" 1
  err_has "truncated download refused" "error: downloaded file is not claude-multi-setup.sh; installed copy untouched"
  assert_same_file "installed copy byte-identical after the truncated download" "$T/newer.sh" "$inst"
  # a missing file (curl exits 22)
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/missing.sh" -- update
  assert_rc "update (download fails)" 1
  err_matches "download failure is an 'error: ' line" '^error: '
  assert_same_file "installed copy byte-identical after the failed download" "$T/newer.sh" "$inst"
  # --dry-run installs nothing
  stamp
  run_script "CLAUDE_MULTI_UPDATE_URL=file://$T/newer2.sh" -- update --dry-run
  assert_rc "update --dry-run" 0
  out_matches "dry-run reports what it would do" '^  \[dry-run\] would update '
  out_has "dry-run names the new version" "9.9.10"
  assert_same_file "dry-run installed nothing" "$T/newer.sh" "$inst"
  assert_eq "dry-run rewrote nothing under HOME" "" "$(newer_than "$T/stamp" | grep -v -x -e "$H" -e "$H/stub-curl.log")"
  # without the hook the default URL is used (the stub cannot serve it → exit 1), and CLAUDE_MULTI_REF selects the ref
  rm -f "$H/stub-curl.log"
  run_script -- update
  assert_rc "update from the default URL (unserved by the stub)" 1
  assert_file_has "default URL is the main branch on raw.githubusercontent.com" "$H/stub-curl.log" \
    "https://raw.githubusercontent.com/hanslemm/claude-multi/main/skills/claude-multi/scripts/claude-multi-setup.sh"
  run_script CLAUDE_MULTI_REF=v1.1.0 -- update
  assert_file_has "CLAUDE_MULTI_REF selects the ref" "$H/stub-curl.log" "/hanslemm/claude-multi/v1.1.0/skills/claude-multi/scripts/claude-multi-setup.sh"
  assert_same_file "installed copy still the newer file" "$T/newer.sh" "$inst"
  assert_seed_untouched
}

case_T24() { # settings sync: each account's settings.json mirrors the shared file when that is safe
  local sh="$H/.claude-shared/settings.json" a="$H/.claude-accounts/alice/settings.json" b="$H/.claude-accounts/hans-acme/settings.json"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  assert_exists "alice settings.json created" "$a"
  assert_mode "alice settings.json is mode 600" "$a" "-rw-------"
  assert_file_has "alice settings carries the shared allow rule" "$a" 'Bash(ls:*)'
  assert_eq "settings-sync.tsv has 4 rows" "4" "$(grep -c "$(printf '\t')" "$H/.claude-multi/settings-sync.tsv")"
  run_script -- status
  out_line "status: all in sync" "settings: 4 in sync, 0 pending, 0 modified"
  stamp
  run_script -- setup
  out_line "second setup says No changes" "No changes — everything was already in place."
  assert_eq "second setup wrote nothing" "" "$(newer_than "$T/stamp")"
  # an untouched Claude-created file (theme only) is replaced, theme preserved
  printf '{\n  "theme": "light"\n}\n' > "$a"
  run_script -- sync
  assert_rc "sync (untouched alice)" 0
  out_has "alice synced" "settings: alice synced"
  assert_file_has "alice theme preserved" "$a" '"theme": "light"'
  assert_file_has "alice has the shared allow rule again" "$a" 'Bash(ls:*)'
  # a change to the shared file propagates to accounts the tool wrote
  jq '. + {model: "opus"}' "$sh" > "$T/sh.new" && cp "$T/sh.new" "$sh"
  run_script -- sync
  assert_rc "sync after a shared edit" 0
  assert_file_has "alice got the new key" "$a" '"model": "opus"'
  assert_file_has "hans-acme got the new key" "$b" '"model": "opus"'
  run_script -- status
  out_line "status: all in sync after propagation" "settings: 4 in sync, 0 pending, 0 modified"
  # a copy edited inside the account is kept and reported; --force <slug> overwrites just that one
  printf '{\n  "permissions": {\n    "allow": ["Bash(x:*)"]\n  }\n}\n' > "$b"
  run_script -- sync
  assert_rc "sync with a modified copy" 0
  out_has "hans-acme kept" "settings: hans-acme modified since the last sync — kept"
  assert_file_has "kept copy untouched" "$b" 'Bash(x:*)'
  run_script -- status
  out_line "status counts the modified copy" "settings: 3 in sync, 0 pending, 1 modified"
  run_script -- setup
  err_matches "setup warns about the kept copy" 'settings: hans-acme modified since the last sync'
  run_script -- sync --force hans-acme
  assert_rc "sync --force hans-acme" 0
  out_has "forced overwrite reported" "settings: hans-acme overwritten (--force)"
  assert_file_has "forced copy has the shared allow rule" "$b" 'Bash(ls:*)'
  assert_file_lacks "forced copy lost its own rule" "$b" 'Bash(x:*)'
  # --force with no slug overwrites every modified copy
  printf '{"permissions": {"allow": ["Bash(y:*)"]}}\n' > "$a"
  printf '{"permissions": {"allow": ["Bash(y:*)"]}}\n' > "$b"
  run_script -- sync --force
  assert_eq "two copies overwritten" "2" "$(grep -c 'overwritten (--force)' "$T/out")"
  # dry-run writes nothing
  printf '{\n  "theme": "x"\n}\n' > "$a"
  stamp
  run_script -- sync --dry-run
  assert_rc "sync --dry-run" 0
  out_has "dry-run would sync alice" "[dry-run] would sync the shared settings into $a"
  assert_eq "dry-run wrote nothing" "" "$(newer_than "$T/stamp")"
  run_script -- setup --force
  assert_rc "--force outside sync is a usage error" 2
  # the read-block trap: a "Block" answer persists blockReadsOutsideWorkingDirectories: true in the account file; every pass names it
  printf '{\n  "theme": "auto",\n  "permissions": {\n    "blockReadsOutsideWorkingDirectories": true\n  }\n}\n' > "$a"
  run_script -- sync
  assert_rc "sync with the read-block key" 0
  err_has "sync warns about the read block on alice" "account alice sets permissions.blockReadsOutsideWorkingDirectories: true"
  err_has "the warning names the fix" "Remove that key from $a and restart"
  run_script -- status
  assert_rc "status with the read-block key" 0
  err_has "status warns about the read block on alice" "account alice sets permissions.blockReadsOutsideWorkingDirectories: true"
  run_script -- setup
  err_has "setup warns about the read block on alice" "account alice sets permissions.blockReadsOutsideWorkingDirectories: true"
  jq '. + {permissions: {blockReadsOutsideWorkingDirectories: true}}' "$sh" > "$T/sh.rb" && cp "$T/sh.rb" "$sh"
  run_script -- status
  err_has "status warns when the SHARED file carries the key" "the shared settings file sets permissions.blockReadsOutsideWorkingDirectories: true"
  assert_rc_untouched
}

case_T25() { # settings.local.json is folded into the shared file
  local sh="$H/.claude-shared/settings.json"
  printf '{"permissions": {"allow": ["A"]}, "env": {"X": "1"}}\n' > "$H/.claude/settings.json"
  printf '{"permissions": {"allow": ["A", "B"]}, "env": {"Y": "2"}, "hooks": {"Stop": [{"matcher": "", "hooks": [{"type": "command", "command": "true"}]}]}}\n' > "$H/.claude/settings.local.json"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  out_has "seeding mentions the merge" "merged with settings.local.json"
  assert_file_has "shared has A" "$sh" '"A"'
  assert_file_has "shared has B" "$sh" '"B"'
  assert_file_has "shared has env X" "$sh" '"X"'
  assert_file_has "shared has env Y" "$sh" '"Y"'
  assert_file_has "shared has the Stop hook" "$sh" '"Stop"'
  assert_mode "shared settings.json is mode 600" "$sh" "-rw-------"
  assert_file_has "account copy has the hook too" "$H/.claude-accounts/alice/settings.json" '"Stop"'
  stamp
  run_script -- sync --merge-local
  assert_rc "sync --merge-local (already merged)" 0
  out_has "already merged" "already merged"
  out_line "repeated merge says No changes" "No changes — everything was already in place."
  assert_eq "repeated merge wrote nothing" "" "$(newer_than "$T/stamp")"
  # a shared file seeded earlier gains new local keys later
  printf '{"permissions": {"allow": ["A", "C"]}, "env": {"Z": "3"}}\n' > "$H/.claude/settings.local.json"
  run_script -- sync --merge-local
  assert_rc "sync --merge-local (new local keys)" 0
  out_has "merge reported" "merge $H/.claude/settings.local.json into $sh"
  assert_file_has "shared gained C" "$sh" '"C"'
  assert_file_has "shared gained Z" "$sh" '"Z"'
  assert_file_has "shared kept B" "$sh" '"B"'
  assert_file_has "accounts re-synced with C" "$H/.claude-accounts/alice/settings.json" '"C"'
  # without jq and python3 the merge is skipped with a warning and the shared file is untouched
  cp "$sh" "$T/shared.before"
  printf '{"env": {"W": "4"}}\n' > "$H/.claude/settings.local.json"
  shadow_tools jq python3
  run_script -- sync --merge-local
  assert_rc "sync --merge-local without tools" 0
  err_matches "warns that no tool can merge" 'neither jq nor python3'
  assert_same_file "shared unchanged without tools" "$T/shared.before" "$sh"
  assert_rc_untouched
}

case_T26() { # shared plugins link (§14): ~/.claude/plugins absent, then present; empty / non-empty account dirs; --relink after mv
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com${NL}3${TAB}carol@example.com"
  local ap="$H/.claude-accounts/alice/plugins" bp="$H/.claude-accounts/bob/plugins" cp_="$H/.claude-accounts/carol/plugins"
  set_cswap absent
  # 1. the default account has never started Claude Code: no ~/.claude/plugins → nothing linked, one warning, exit 0
  rm -rf "$H/.claude/plugins"; snapshot_seed; touch "$T/stamp-seed"
  mkdir -p "$ap"                                                                    # alice: EMPTY real dir
  mkdir -p "$bp/cache/m/p"; printf 'x\n' > "$bp/cache/m/p/f"                          # bob: non-empty real dir
  printf '{"version": 2, "plugins": {"p@m": []}}\n' > "$bp/installed_plugins.json"
  cp "$bp/installed_plugins.json" "$T/bob-plugins.before"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup without ~/.claude/plugins (a warning, not an error)" 0
  err_has "warning names ~/.claude/plugins" "$H/.claude/plugins"
  err_has "warning says plugins are not shared yet" "not shared"
  assert_eq "exactly one plugins warning for three accounts" "1" "$(count_matches "$T/err" 'plugins')"
  assert_absent "carol/plugins not created" "$cp_"
  assert_dir "alice/plugins left as a real dir" "$ap"
  assert_dir "bob/plugins left as a real dir" "$bp"
  out_has "summary says plugins are not shared yet" "Shared plugins: not yet"
  assert_seed_untouched
  run_script -- status
  assert_rc "status without ~/.claude/plugins" 0
  out_line "status: plugins line names the missing dir" "plugins: $H/.claude/plugins missing (start plain claude once, then relink)"
  # 2. the default account has started once (~/.claude/plugins exists): setup links it; alice replaced, bob warned + intact, carol linked
  mkdir -p "$H/.claude/plugins"; printf '{"version": 2, "plugins": {}}\n' > "$H/.claude/plugins/installed_plugins.json"
  snapshot_seed; touch "$T/stamp-seed"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup with ~/.claude/plugins (bob's warning is not an error)" 0
  assert_link_to "alice: empty dir replaced by the link" "$ap" "$H/.claude/plugins"
  out_has "change line says 'replace empty dir'" "replace empty dir"
  assert_link_to "carol: linked" "$cp_" "$H/.claude/plugins"
  assert_dir "bob: non-empty dir left alone" "$bp"
  assert_same_file "bob's installed_plugins.json intact" "$T/bob-plugins.before" "$bp/installed_plugins.json"
  assert_exists "bob's cache intact" "$bp/cache/m/p/f"
  err_has "warning names bob's path" "$bp"
  err_has "warning says left alone" "left alone"
  err_has "warning prints the mv that moves it aside" "mv '$bp' '$bp.unshared'"
  out_has "summary: Shared plugins line names ~/.claude/plugins" "Shared plugins: $H/.claude/plugins"
  assert_seed_untouched
  run_script -- status
  out_line "status: 2 shared, 1 own" "plugins: 2 shared, 1 own, 0 pending"
  # 3. bob moves the dir aside (no session of that account running) and relinks
  mv "$bp" "$bp.unshared"
  run_script -- --relink
  assert_rc "--relink after the mv" 0
  assert_link_to "bob: linked by --relink" "$bp" "$H/.claude/plugins"
  assert_same_file "bob's moved-aside registry intact" "$T/bob-plugins.before" "$bp.unshared/installed_plugins.json"
  assert_eq "exactly one change line" "1" "$(count_matches "$T/out" '^  \+ ')"
  out_matches "the change line is bob's plugins link" '^  \+ link .*bob/plugins'
  assert_file_empty "no warning once every account is linked" "$T/err"
  run_script -- status
  out_line "status: 3 shared" "plugins: 3 shared, 0 own, 0 pending"
  run_script -- --relink
  out_line "another --relink is a no-op" "No changes — everything was already in place."
  assert_seed_untouched
}

case_T27() { # executable launchers (§15): a real file per account, the function delegates, remove prunes
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com"
  local bin="$H/.claude-multi/bin"
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0

  assert_dir "bin/ is a real directory" "$bin"
  assert_exists "alice launcher exists" "$bin/claude-alice"
  assert_exists "bob launcher exists" "$bin/claude-bob"
  assert_mode "alice launcher is executable" "$bin/claude-alice" "-rwxr-xr-x"
  assert_first_line "alice launcher is a sh script" "$bin/claude-alice" "#!/bin/sh"

  # The point of the file: anything that spawns a process can use it. `env -i` is deliberate --
  # an empty environment proves the launcher needs neither aliases.sh nor an interactive shell,
  # which is exactly what cron, CI and a tool reading a command out of config give it.
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" hello > "$T/launch.out" 2>&1
  local lrc=$?
  assert_eq "launcher exit 0" "0" "$lrc"
  assert_file_has "launcher pinned alice's config dir" "$T/launch.out" \
    "CLAUDE_CONFIG_DIR=$H/.claude-accounts/alice"
  assert_file_has "launcher passed the argument through" "$T/launch.out" "hello"
  assert_file_has "launcher handed on the shared mcp config" "$T/launch.out" "mcp.json"

  # §20: "Resume this session with:" at exit must print this launcher, whatever name the environment carried in.
  assert_file_line "launcher names itself for the resume hint" "$T/launch.out" "stub hint=claude-alice"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" CLAUDE_CODE_RESUME_HINT_COMMAND=claude-bob \
    "$bin/claude-alice" > "$T/launch-hint.out" 2>&1
  assert_file_line "launcher replaces an inherited resume-hint name" "$T/launch-hint.out" "stub hint=claude-alice"

  # §20: a session started with --worktree keeps Claude Code's own hint, the only one that names the worktree:
  # `claude-alice --resume <id>` would go on in the main checkout. Also over a name that cuse exported.
  local wt
  for wt in '--worktree' '--worktree feat' '--worktree=feat' '-w' '-w feat' '-wfeat' '-cw' '-cw feat' '-cwfeat' \
    '-pw feat' '-pwfeat' '-pcw feat' '-cpw feat' '-ccw feat' '-cccw feat' '-pcpcwfeat' \
    '--model haiku -w feat'; do
    # shellcheck disable=SC2086  # $wt holds several arguments
    env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" CLAUDE_CODE_RESUME_HINT_COMMAND=claude-bob \
      "$bin/claude-alice" $wt > "$T/launch-wt.out" 2>&1
    assert_file_line "launcher leaves the hint to Claude Code for: $wt" "$T/launch-wt.out" "stub hint=<unset>"
    assert_file_has "launcher passes on: $wt" "$T/launch-wt.out" "settings.json $wt"
  done
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" 'fix the --worktree flag' > "$T/launch-wt.out" 2>&1
  assert_file_line "a prompt that mentions --worktree is not the flag" "$T/launch-wt.out" "stub hint=claude-alice"
  for wt in -c -p -nw -dw -cnw -ccnw --w -; do # -n and -d take the rest of the word as their value
    env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" "$wt" > "$T/launch-wt.out" 2>&1
    assert_file_line "$wt is not the worktree flag" "$T/launch-wt.out" "stub hint=claude-alice"
  done
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" -- -w > "$T/launch-wt.out" 2>&1
  assert_file_line "after -- nothing is a flag" "$T/launch-wt.out" "stub hint=claude-alice"

  # ANTHROPIC_API_KEY outranks the subscription login; the launcher must remove it.
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" \
    ANTHROPIC_API_KEY=sk-should-not-survive ANTHROPIC_AUTH_TOKEN=t CLAUDE_CODE_OAUTH_TOKEN=o \
    "$bin/claude-alice" > "$T/launch-key.out" 2>&1
  assert_file_has "launcher unset ANTHROPIC_API_KEY" "$T/launch-key.out" "KEY=<unset>"
  assert_file_has "launcher unset ANTHROPIC_AUTH_TOKEN" "$T/launch-key.out" "AUTH_TOKEN=<unset>"
  assert_file_has "launcher unset CLAUDE_CODE_OAUTH_TOKEN" "$T/launch-key.out" "OAUTH=<unset>"

  # One implementation: the shell function is a wrapper, not a copy.
  assert_file_has "aliases.sh knows the bin dir" "$H/.claude-multi/aliases.sh" "CLAUDE_MULTI_BIN_DIR"
  assert_file_has "_claude_multi_run delegates to the launcher" "$H/.claude-multi/aliases.sh" \
    '"$CLAUDE_MULTI_BIN_DIR/claude-$slug"'
  assert_file_lacks "the run helper no longer execs claude itself" "$H/.claude-multi/aliases.sh" \
    'exec "$bin" --mcp-config'

  # A missing account must not leave a launcher that would pin a directory that is gone.
  run_script -- remove bob@example.com
  assert_rc "remove bob" 0
  assert_absent "bob's launcher was pruned" "$bin/claude-bob"
  assert_exists "alice's launcher survived" "$bin/claude-alice"
}

case_T28() { # §16.2 the migration table: one project per row, one run; then the rollback and the status counts
  local seedp="$H/.claude/projects" store="$H/.claude-shared/memory" al="$H/.claude-accounts/alice/projects"
  local p1="-r-move" p2="-r-empty" p3="-r-conflict" p4="-r-linked" p5="-r-elsewhere" p6="-r-emptystore" p7="-r-storeonly" p8="-r-rollback" p9="-r-dangling"
  local rows="1${TAB}alice@example.com"
  set_cswap absent
  mkdir -p "$seedp/$p1/memory"; printf 'one\n' > "$seedp/$p1/memory/MEMORY.md"            # real dir | store absent
  mkdir -p "$seedp/$p2/memory" "$store/$p2"; printf 'two\n' > "$store/$p2/MEMORY.md"       # empty real dir | store present
  mkdir -p "$seedp/$p3/memory" "$store/$p3"                                                # non-empty | non-empty
  printf 'seed side\n' > "$seedp/$p3/memory/SEED.md"; printf 'store side\n' > "$store/$p3/STORE.md"
  mkdir -p "$seedp/$p4" "$store/$p4"; printf 'four\n' > "$store/$p4/MEMORY.md"             # link to the store | present
  ln -s "$store/$p4" "$seedp/$p4/memory"
  mkdir -p "$seedp/$p5" "$T/elsewhere"; printf 'five\n' > "$T/elsewhere/MEMORY.md"         # link elsewhere | absent
  ln -s "$T/elsewhere" "$seedp/$p5/memory"
  mkdir -p "$seedp/$p6/memory" "$store/$p6"; printf 'six\n' > "$seedp/$p6/memory/MEMORY.md"  # non-empty | present but empty
  mkdir -p "$seedp/$p7" "$store/$p7"; printf 'seven\n' > "$store/$p7/MEMORY.md"            # no memory in ~/.claude | present
  mkdir -p "$seedp/$p9"; ln -s "$store/$p9" "$seedp/$p9/memory"                            # link to the store | absent
  mkdir -p "$al/$p3"; ln -s "$seedp/$p3/memory" "$al/$p3/memory"                           # alice: a v1.4 link into ~/.claude
  run_script -- status
  out_line "status before: what is shared, what a run would move, what needs a human" "memory: 2 shared, 3 still in ~/.claude, 0 in one account, 3 conflicts"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup (a conflict is a warning, not an error)" 0
  # row 1: real dir, no store → moved, a link stays behind
  assert_file_has "row 1: the folder is in the store" "$store/$p1/MEMORY.md" 'one'
  assert_link_to "row 1: ~/.claude links to the store" "$seedp/$p1/memory" "$store/$p1"
  assert_link_to "row 1: alice links to the store" "$al/$p1/memory" "$store/$p1"
  # row 2: empty real dir, store present → replaced with a link
  assert_link_to "row 2: the empty dir became a link" "$seedp/$p2/memory" "$store/$p2"
  assert_file_has "row 2: the store's file is intact" "$store/$p2/MEMORY.md" 'two'
  out_has "row 2: reported as 'replace empty dir'" "replace empty dir $seedp/$p2/memory"
  # row 3: both non-empty → nothing changes, both paths named
  assert_dir "row 3: ~/.claude still holds its folder" "$seedp/$p3/memory"
  assert_file_has "row 3: the ~/.claude side is intact" "$seedp/$p3/memory/SEED.md" 'seed side'
  assert_file_has "row 3: the store side is intact" "$store/$p3/STORE.md" 'store side'
  assert_absent "row 3: nothing was merged into the store" "$store/$p3/SEED.md"
  assert_absent "row 3: nothing was merged into ~/.claude" "$seedp/$p3/memory/STORE.md"
  err_matches "row 3: the warning says conflict" 'warning: .*conflict'
  err_has "row 3: the warning names the ~/.claude path" "$seedp/$p3/memory"
  err_has "row 3: the warning names the store path" "$store/$p3"
  assert_link_to "row 3: alice's link is not repointed" "$al/$p3/memory" "$seedp/$p3/memory"
  # row 4: already a link to the store → nothing
  assert_link_to "row 4: the link is as it was" "$seedp/$p4/memory" "$store/$p4"
  out_lacks "row 4: no change line names it" "$seedp/$p4/memory"
  assert_link_to "row 4: alice links to the store" "$al/$p4/memory" "$store/$p4"
  # row 5: a link somewhere else → left alone, warned
  assert_link_to "row 5: the link is as it was" "$seedp/$p5/memory" "$T/elsewhere"
  err_has "row 5: the warning names the path" "$seedp/$p5/memory"
  assert_absent "row 5: no store folder made" "$store/$p5"
  assert_absent "row 5: nothing linked for alice" "$al/$p5"
  assert_file_has "row 5: the other folder is intact" "$T/elsewhere/MEMORY.md" 'five'
  # a link to a store folder that is gone → left alone, warned; nothing is created for it
  assert_link_to "dangling: the link is as it was" "$seedp/$p9/memory" "$store/$p9"
  err_has "dangling: the warning says the folder does not exist" "$store/$p9, which does not exist"
  assert_absent "dangling: no store folder made" "$store/$p9"
  assert_absent "dangling: nothing linked for alice" "$al/$p9"
  # beyond the table: an empty store folder does not block the move; a store with no memory in ~/.claude gets its link
  assert_file_has "empty store folder: ~/.claude's files moved in" "$store/$p6/MEMORY.md" 'six'
  assert_link_to "empty store folder: ~/.claude links to the store" "$seedp/$p6/memory" "$store/$p6"
  assert_link_to "store only: ~/.claude gains the link" "$seedp/$p7/memory" "$store/$p7"
  assert_link_to "store only: alice links to the store" "$al/$p7/memory" "$store/$p7"
  run_script -- status
  out_line "status after: only the three a human must settle remain" "memory: 5 shared, 0 still in ~/.claude, 0 in one account, 3 conflicts"
  # the warnings repeat on a re-run; nothing else happens
  run_script -- setup
  assert_rc "second setup" 0
  out_line "second setup says No changes" "No changes — everything was already in place."
  err_matches "the conflict is still reported" 'warning: .*conflict'
  # rollback: when the link cannot be made, the folder goes back where it was
  mkdir -p "$seedp/$p8/memory"; printf 'eight\n' > "$seedp/$p8/memory/MEMORY.md"
  printf '#!/bin/sh\nexit 1\n' > "$H/bin/ln"; chmod 755 "$H/bin/ln"
  run_script -- --relink
  assert_rc "--relink with a failing ln" 1
  assert_dir "rollback: ~/.claude holds the folder again" "$seedp/$p8/memory"
  assert_file_has "rollback: its file is intact" "$seedp/$p8/memory/MEMORY.md" 'eight'
  assert_absent "rollback: nothing left in the store" "$store/$p8"
  err_has "rollback: the error says it was moved back" "moved back"
  rm -f "$H/bin/ln"
  run_script -- --relink
  assert_rc "--relink once ln works again" 0
  assert_link_to "then the move goes through" "$seedp/$p8/memory" "$store/$p8"
  assert_file_has "and the file is in the store" "$store/$p8/MEMORY.md" 'eight'
}

case_T29() { # upgrade from the v1.4 layout: --dry-run, the move, account links repointed off ~/.claude, idempotent re-run
  local pa="-Users-x-repo-a" pb="-Users-x-repo-b" seedp="$H/.claude/projects" store="$H/.claude-shared/memory"
  local al="$H/.claude-accounts/alice/projects" bo="$H/.claude-accounts/bob/projects"
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com" tree
  set_cswap absent
  mkdir -p "$seedp/$pa/memory" "$seedp/$pb/memory" "$al/$pa" "$al/$pb" "$bo/$pa"
  printf '# memory a\n' > "$seedp/$pa/memory/MEMORY.md"; printf '# memory b\n' > "$seedp/$pb/memory/MEMORY.md"
  ln -s "$seedp/$pa/memory" "$al/$pa/memory"; ln -s "$seedp/$pb/memory" "$al/$pb/memory"   # what v1.4 made
  ln -s "$seedp/$pa/memory" "$bo/$pa/memory"
  tree=$( cd "$H" && find . ! -path './bin*' | sort )
  stamp
  run_script "ACCOUNT_ROWS=$rows" -- setup --dry-run
  assert_rc "setup --dry-run" 0
  out_line "dry-run: would move" "  [dry-run] would move $seedp/$pa/memory to $store/$pa"
  out_line "dry-run: would link ~/.claude to the store" "  [dry-run] would link $seedp/$pa/memory -> $store/$pa"
  out_line "dry-run: would repoint alice's link" "  [dry-run] would repoint $al/$pa/memory -> $store/$pa (was $seedp/$pa/memory)"
  out_line "dry-run: would link bob's missing repo-b" "  [dry-run] would link $bo/$pb/memory -> $store/$pb"
  assert_eq "dry-run: no '  + ' change lines" "0" "$(count_matches "$T/out" '^  \+ ')"
  assert_eq "dry-run: same file tree" "$tree" "$( cd "$H" && find . ! -path './bin*' | sort )"
  assert_eq "dry-run: nothing modified" "" "$(newer_than "$T/stamp")"
  assert_dir "dry-run: the folder is still in ~/.claude" "$seedp/$pa/memory"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0
  assert_link_to "~/.claude repo-a links to the store" "$seedp/$pa/memory" "$store/$pa"
  assert_link_to "alice repo-a: repointed straight to the store" "$al/$pa/memory" "$store/$pa"
  assert_link_to "alice repo-b: repointed straight to the store" "$al/$pb/memory" "$store/$pb"
  assert_link_to "bob repo-a: repointed straight to the store" "$bo/$pa/memory" "$store/$pa"
  assert_link_to "bob repo-b: linked" "$bo/$pb/memory" "$store/$pb"
  out_line "the repoint names the old target" "  + repoint $al/$pa/memory -> $store/$pa (was $seedp/$pa/memory)"
  assert_file_has "the memory reads the same through alice" "$al/$pa/memory/MEMORY.md" '# memory a'
  assert_file_has "the memory reads the same through ~/.claude" "$seedp/$pb/memory/MEMORY.md" '# memory b'
  assert_eq "no account link goes through ~/.claude any more" "" \
    "$(find "$H/.claude-accounts" -name memory -type l -exec readlink {} \; | grep -F "$H/.claude/" || true)"
  run_script -- status
  out_line "status: both repos shared" "memory: 2 shared, 0 still in ~/.claude, 0 in one account, 0 conflicts"
  # idempotent: setup and --relink again change nothing
  stamp
  run_script -- setup
  assert_rc "second setup" 0
  out_line "second setup says No changes" "No changes — everything was already in place."
  assert_eq "second setup modified nothing" "" "$(newer_than "$T/stamp")"
  run_script -- --relink
  assert_rc "--relink" 0
  out_line "--relink says No changes" "No changes — everything was already in place."
  assert_eq "--relink modified nothing" "" "$(newer_than "$T/stamp")"
  assert_file_empty "no warning anywhere" "$T/err"
}

case_T30() { # a machine where one project was moved by hand: ~/.claude and the accounts already link to the store
  local pa="-Users-x-repo-a" pb="-Users-x-repo-b" seedp="$H/.claude/projects" store="$H/.claude-shared/memory"
  local al="$H/.claude-accounts/alice/projects" bo="$H/.claude-accounts/bob/projects"
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com" im
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup before any repo has memory" 0
  mkdir -p "$store/$pa" "$seedp/$pa" "$al/$pa" "$bo/$pa"; chmod 700 "$al/$pa" "$bo/$pa"
  printf '# by hand\n' > "$store/$pa/MEMORY.md"
  ln -s "$store/$pa" "$seedp/$pa/memory"; ln -s "$store/$pa" "$al/$pa/memory"; ln -s "$store/$pa" "$bo/$pa/memory"
  # a second project whose ~/.claude link is spelled differently (trailing slash) but lands on the same folder
  mkdir -p "$store/$pb" "$seedp/$pb" "$al/$pb" "$bo/$pb"; chmod 700 "$al/$pb" "$bo/$pb"
  ln -s "$store/$pb/" "$seedp/$pb/memory"; ln -s "$store/$pb" "$al/$pb/memory"; ln -s "$store/$pb" "$bo/$pb/memory"
  im=$(inode_of "$store/$pa")
  stamp
  run_script -- setup
  assert_rc "setup on the hand-migrated machine" 0
  out_line "setup says No changes" "No changes — everything was already in place."
  run_script -- --relink
  assert_rc "--relink on the hand-migrated machine" 0
  out_line "--relink says No changes" "No changes — everything was already in place."
  assert_eq "nothing modified" "" "$(newer_than "$T/stamp")"
  assert_eq "the store folder is the same folder" "$im" "$(inode_of "$store/$pa")"
  assert_link_to "~/.claude link as made by hand" "$seedp/$pa/memory" "$store/$pa"
  assert_link_to "alice link as made by hand" "$al/$pa/memory" "$store/$pa"
  assert_file_empty "no warning" "$T/err"
  run_script -- status
  assert_link_to "a link spelled another way is left as it is" "$seedp/$pb/memory" "$store/$pb/"
  out_line "status counts both as shared" "memory: 2 shared, 0 still in ~/.claude, 0 in one account, 0 conflicts"
}

case_T31() { # §16.3 the two memory allow rules: the shared file, the account copies, a modified copy, --relink, no jq/python3
  local sh="$H/.claude-shared/settings.json" a="$H/.claude-accounts/alice/settings.json" b="$H/.claude-accounts/bob/settings.json"
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com"
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0
  assert_file_has "shared: writes through an account's memory path are allowed" "$sh" "\"$MEM_RULE_ACCT\""
  assert_file_has "shared: writes into the store are allowed" "$sh" "\"$MEM_RULE_STORE\""
  assert_eq "shared: appended after the seeded rule" "[\"Bash(ls:*)\",\"$MEM_RULE_ACCT\",\"$MEM_RULE_STORE\"]" "$(jq -c '.permissions.allow' "$sh")"
  assert_eq "shared: every other key as seeded, in order" "$(jq -c 'del(.permissions)' "$H/.claude/settings.json")" "$(jq -c 'del(.permissions)' "$sh")"
  assert_mode "shared settings.json is mode 600" "$sh" "-rw-------"
  out_has "the change is reported" "allow memory writes in $sh"
  assert_file_has "alice's own settings.json carries the account-path rule" "$a" "\"$MEM_RULE_ACCT\""
  assert_file_has "alice's own settings.json carries the store rule" "$a" "\"$MEM_RULE_STORE\""
  assert_same_file "the seed in ~/.claude is not edited" "$FIX/seed-settings.json" "$H/.claude/settings.json"
  stamp
  run_script -- setup
  out_line "second setup says No changes" "No changes — everything was already in place."
  assert_eq "second setup wrote nothing" "" "$(newer_than "$T/stamp")"
  assert_eq "each rule is there once" "1 1" "$(grep -cF "\"$MEM_RULE_ACCT\"" "$sh") $(grep -cF "\"$MEM_RULE_STORE\"" "$sh")"
  # a shared file that has one of the two gains only the other; --relink delivers it to the accounts too
  printf '{"permissions": {"allow": ["%s", "Bash(z:*)"]}, "model": "opus"}\n' "$MEM_RULE_STORE" > "$sh"
  run_script -- --relink
  assert_rc "--relink" 0
  assert_eq "only the missing rule is added, at the end" "[\"$MEM_RULE_STORE\",\"Bash(z:*)\",\"$MEM_RULE_ACCT\"]" "$(jq -c '.permissions.allow' "$sh")"
  assert_file_has "the user's other key survives" "$sh" '"model": "opus"'
  assert_file_has "--relink carried the rule into alice's own settings.json" "$a" "\"$MEM_RULE_ACCT\""
  assert_file_has "and the user's rule with it" "$a" '"Bash(z:*)"'
  # a copy edited inside the account is kept (§13) — and still gains the two rules, additively
  printf '{\n  "permissions": {\n    "allow": ["Bash(x:*)"]\n  },\n  "model": "haiku"\n}\n' > "$b"
  run_script -- setup
  assert_rc "setup with a modified copy" 0
  assert_eq "bob: his rule first, then the two memory rules" "[\"Bash(x:*)\",\"$MEM_RULE_ACCT\",\"$MEM_RULE_STORE\"]" "$(jq -c '.permissions.allow' "$b")"
  assert_file_has "bob: his own key kept (not overwritten by the shared file)" "$b" '"model": "haiku"'
  out_has "bob: the change is reported" "allow memory writes in $b"
  err_matches "bob: still reported as modified" 'settings: bob modified since the last sync'
  run_script -- status
  out_line "status still counts bob as modified" "settings: 1 in sync, 0 pending, 1 modified"
  run_script -- setup
  out_line "the rules are added to bob once" "No changes — everything was already in place."
  # opting out: with the two rules under permissions.ask (the prompt back) the presence test finds them and adds nothing
  printf '{"permissions": {"allow": ["Bash(w:*)"], "ask": ["%s", "%s"]}}\n' "$MEM_RULE_ACCT" "$MEM_RULE_STORE" > "$sh"
  cp "$sh" "$T/sh.optout"
  run_script -- setup
  assert_rc "setup with the two rules under ask" 0
  assert_same_file "opt-out: the shared file is exactly as the user wrote it" "$T/sh.optout" "$sh"
  assert_file_has "opt-out: alice's synced copy carries them under ask too" "$a" '"ask"'
  assert_eq "opt-out: nothing was added to alice's allow list" '["Bash(w:*)"]' "$(jq -c '.permissions.allow' "$a")"
  # without jq and python3 the rules cannot be merged: a warning names both, the file is untouched
  printf '{"permissions": {"allow": ["Bash(q:*)"]}}\n' > "$sh"; cp "$sh" "$T/sh.before"
  shadow_tools jq python3
  run_script -- setup
  assert_rc "setup without jq/python3" 0
  err_has "the warning names the account-path rule" "$MEM_RULE_ACCT"
  err_has "the warning names the store rule" "$MEM_RULE_STORE"
  assert_same_file "the shared file is untouched without tools" "$T/sh.before" "$sh"
  assert_rc_untouched
}

case_T32() { # §16.7 adoption: memory first created inside an account becomes the shared folder
  local seedp="$H/.claude/projects" store="$H/.claude-shared/memory"
  local al="$H/.claude-accounts/alice/projects" bo="$H/.claude-accounts/bob/projects"
  local q1="-q-only-alice" q2="-q-empty-seed" q3="-q-both" q4="-q-store-full" q5="-q-empty-only" q6="-q-empty-store" q7="-q-rollback"
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com" i1 ia tree
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup before any repo has memory" 0
  mkdir -p "$al/$q1/memory"; printf 'one\n' > "$al/$q1/memory/MEMORY.md"                  # only alice; ~/.claude never saw the repo
  mkdir -p "$al/$q2/memory" "$seedp/$q2/memory"; printf 'two\n' > "$al/$q2/memory/MEMORY.md"  # alice; ~/.claude has an EMPTY folder
  mkdir -p "$al/$q3/memory" "$bo/$q3/memory"                                             # alice AND bob hold files
  printf 'alice side\n' > "$al/$q3/memory/A.md"; printf 'bob side\n' > "$bo/$q3/memory/B.md"
  mkdir -p "$al/$q4/memory" "$store/$q4"                                                 # alice; the store already holds files
  printf 'alice own\n' > "$al/$q4/memory/OWN.md"; printf 'shared\n' > "$store/$q4/MEMORY.md"
  mkdir -p "$al/$q5/memory"                                                              # alice: an EMPTY folder, nothing anywhere else
  mkdir -p "$al/$q6/memory" "$store/$q6" "$seedp/$q6"; printf 'six\n' > "$al/$q6/memory/MEMORY.md"  # alice; an empty store folder ~/.claude links to
  ln -s "$store/$q6" "$seedp/$q6/memory"
  i1=$(inode_of "$al/$q1/memory")
  run_script -- status
  out_line "status before: three to adopt, two for a human" "memory: 0 shared, 0 still in ~/.claude, 3 in one account, 2 conflicts"
  tree=$( cd "$H" && find . ! -path './bin*' | sort )
  stamp
  run_script -- setup --dry-run
  assert_rc "setup --dry-run" 0
  out_line "dry-run: would move alice's folder into the store" "  [dry-run] would move $al/$q1/memory to $store/$q1"
  out_line "dry-run: would leave a link in alice" "  [dry-run] would link $al/$q1/memory -> $store/$q1"
  out_line "dry-run: the empty ~/.claude folder would become a link" "  [dry-run] would replace empty dir $seedp/$q2/memory with link -> $store/$q2"
  out_lacks "dry-run: the empty ~/.claude folder is not what moves" "would move $seedp/$q2/memory"
  out_line "dry-run: bob would be linked to the adopted folder" "  [dry-run] would link $bo/$q1/memory -> $store/$q1"
  assert_eq "dry-run: same file tree" "$tree" "$( cd "$H" && find . ! -path './bin*' | sort )"
  assert_eq "dry-run: nothing modified" "" "$(newer_than "$T/stamp")"
  run_script -- setup
  assert_rc "setup (conflicts are warnings)" 0
  # only alice → her folder IS the store folder now; she and bob link to it; ~/.claude never had the repo, so nothing is made there
  assert_file_has "only alice: her file is in the store" "$store/$q1/MEMORY.md" 'one'
  assert_eq "only alice: moved, not copied (same inode)" "$i1" "$(inode_of "$store/$q1")"
  assert_link_to "only alice: a link stays in her account" "$al/$q1/memory" "$store/$q1"
  assert_link_to "only alice: bob is linked" "$bo/$q1/memory" "$store/$q1"
  assert_absent "only alice: no project dir made in ~/.claude" "$seedp/$q1"
  out_line "only alice: the move is reported" "  + move $al/$q1/memory to $store/$q1"
  # alice + an empty folder in ~/.claude → alice's files are the shared ones, the empty folder becomes a link
  assert_file_has "empty ~/.claude folder: alice's file is in the store" "$store/$q2/MEMORY.md" 'two'
  assert_link_to "empty ~/.claude folder: it became a link" "$seedp/$q2/memory" "$store/$q2"
  assert_link_to "empty ~/.claude folder: alice links to the store" "$al/$q2/memory" "$store/$q2"
  assert_link_to "empty ~/.claude folder: bob links to the store" "$bo/$q2/memory" "$store/$q2"
  # two accounts hold files → never merged: nothing changes, both paths named
  assert_file_has "both: alice's folder is intact" "$al/$q3/memory/A.md" 'alice side'
  assert_file_has "both: bob's folder is intact" "$bo/$q3/memory/B.md" 'bob side'
  assert_dir "both: alice's is still a real folder" "$al/$q3/memory"
  assert_dir "both: bob's is still a real folder" "$bo/$q3/memory"
  assert_absent "both: no store folder made" "$store/$q3"
  err_matches "both: the warning says conflict" 'warning: memory conflict: .*-q-both'
  err_has "both: the warning names alice's path" "$al/$q3/memory"
  err_has "both: the warning names bob's path" "$bo/$q3/memory"
  # the store already holds files → alice's own folder is left alone, the warning says where its files belong
  assert_file_has "store full: alice's own file is intact" "$al/$q4/memory/OWN.md" 'alice own'
  assert_file_has "store full: the shared file is intact" "$store/$q4/MEMORY.md" 'shared'
  assert_absent "store full: nothing merged into the store" "$store/$q4/OWN.md"
  err_has "store full: the warning names alice's path" "$al/$q4/memory"
  assert_link_to "store full: bob links to the store" "$bo/$q4/memory" "$store/$q4"
  # an empty folder holds no memory → nothing is adopted, nothing is created
  assert_dir "empty only: alice's empty folder is left as it is" "$al/$q5/memory"
  assert_absent "empty only: no store folder" "$store/$q5"
  assert_absent "empty only: nothing made for bob" "$bo/$q5"
  # an empty store folder does not block adoption, and the ~/.claude link to it stays valid
  assert_file_has "empty store: alice's file is in the store" "$store/$q6/MEMORY.md" 'six'
  assert_link_to "empty store: alice links to the store" "$al/$q6/memory" "$store/$q6"
  assert_link_to "empty store: the ~/.claude link is as it was" "$seedp/$q6/memory" "$store/$q6"
  assert_file_has "empty store: readable through ~/.claude" "$seedp/$q6/memory/MEMORY.md" 'six'
  run_script -- status
  out_line "status after: three adopted, two for a human" "memory: 3 shared, 0 still in ~/.claude, 0 in one account, 2 conflicts"
  stamp
  run_script -- setup
  assert_rc "second setup" 0
  out_line "second setup says No changes" "No changes — everything was already in place."
  assert_eq "second setup modified nothing" "" "$(newer_than "$T/stamp")"
  # rollback: when the link cannot be made, the folder goes back into the account
  mkdir -p "$al/$q7/memory"; printf 'seven\n' > "$al/$q7/memory/MEMORY.md"
  printf '#!/bin/sh\nexit 1\n' > "$H/bin/ln"; chmod 755 "$H/bin/ln"
  run_script -- --relink
  assert_rc "--relink with a failing ln" 1
  assert_dir "rollback: alice holds the folder again" "$al/$q7/memory"
  assert_file_has "rollback: its file is intact" "$al/$q7/memory/MEMORY.md" 'seven'
  assert_absent "rollback: nothing left in the store" "$store/$q7"
  err_has "rollback: the error says it was moved back" "moved back"
  rm -f "$H/bin/ln"
  run_script -- --relink
  assert_rc "--relink once ln works again" 0
  assert_link_to "then --relink adopts it" "$al/$q7/memory" "$store/$q7"
  assert_file_has "and the file is in the store" "$store/$q7/MEMORY.md" 'seven'
  # only a registered account is a source: a directory under ~/.claude-accounts that is no account is never adopted from.
  # The name with a newline is the dangerous one: cut at the newline it reads as alice's own directory.
  ia=$(inode_of "$H/.claude-accounts/alice")
  mkdir -p "$H/.claude-accounts/stray/projects/-q-stray/memory"; printf 'stray\n' > "$H/.claude-accounts/stray/projects/-q-stray/memory/MEMORY.md"
  mkdir -p "$H/.claude-accounts/alice${NL}x/projects/-q-newline/memory"
  printf 'odd\n' > "$H/.claude-accounts/alice${NL}x/projects/-q-newline/memory/MEMORY.md"
  mkdir -p "$seedp/-q-ctl${NL}-q-ctl2/memory"; printf 'ctl\n' > "$seedp/-q-ctl${NL}-q-ctl2/memory/MEMORY.md"   # a project name with a newline
  run_script -- status
  out_line "not an account / odd names: status does not count them" "memory: 4 shared, 0 still in ~/.claude, 0 in one account, 2 conflicts"
  run_script -- setup
  assert_rc "setup with a stray directory and names that contain a newline" 0
  assert_dir "newline name: alice's account dir is still a real directory" "$H/.claude-accounts/alice"
  assert_eq "newline name: alice's account dir was not moved (same inode)" "$ia" "$(inode_of "$H/.claude-accounts/alice")"
  assert_absent "newline name: nothing appeared in the store" "$store/-q-newline"
  assert_file_has "newline name: the odd folder is untouched" "$H/.claude-accounts/alice${NL}x/projects/-q-newline/memory/MEMORY.md" 'odd'
  assert_file_has "not an account: its folder is untouched" "$H/.claude-accounts/stray/projects/-q-stray/memory/MEMORY.md" 'stray'
  assert_dir "not an account: still a real folder" "$H/.claude-accounts/stray/projects/-q-stray/memory"
  assert_absent "not an account: nothing appeared in the store" "$store/-q-stray"
  assert_dir "project name with a newline: left where it is" "$seedp/-q-ctl${NL}-q-ctl2/memory"
  assert_absent "project name with a newline: no store entry for its first line" "$store/-q-ctl"
  assert_absent "project name with a newline: no store entry for its second line" "$store/-q-ctl2"
  out_lacks "no move was made or reported" "  + move "
}

case_T33() { # §17 the default account follows the shared folders: a link for what it lacks and nothing else; prune; the off switch; launcher, cuse, re-seed
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com"
  local sh="$H/.claude-shared" d="$H/.claude" bin="$H/.claude-multi/bin" tree lrc
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0
  out_has "summary names the default account" "Default account: $d gets a link"
  assert_seed_untouched                                   # the shared folders hold nothing ~/.claude lacks yet
  run_script -- status
  out_line "status: nothing linked, nothing pending" "default: 0 linked, 0 pending"

  # 1. entries added to the shared folders after the seeding: every account sees them, the default account does not
  mkdir -p "$sh/skills/later" "$sh/skills/.hidden" "$sh/skills/with space"
  printf 'later\n' > "$sh/skills/later/SKILL.md"
  printf 'hidden\n' > "$sh/skills/.hidden/SKILL.md"
  printf 'space\n' > "$sh/skills/with space/SKILL.md"
  printf 'echo later\n' > "$sh/commands/later.md"
  printf 'agent\n' > "$sh/agents/helper.md"               # ~/.claude has no agents/ at all
  printf 'the shared demo, edited\n' > "$sh/skills/demo/SKILL.md"   # one name on both sides, two contents
  ln -s "$d/skills/gone" "$sh/skills/gone"                # a shared entry that is a link back into ~/.claude, leading nowhere
  : > "$sh/skills/.DS_Store"
  cp "$d/skills/demo/SKILL.md" "$T/demo.before"
  ( cd "$H" && find .claude | sort ) > "$T/tree.before"
  run_script -- status
  out_line "status: five pending" "default: 0 linked, 5 pending"
  run_script -- link-default --dry-run
  assert_rc "link-default --dry-run" 0
  out_has "dry-run names the skill link" "[dry-run] would link $d/skills/later -> $sh/skills/later"
  out_has "dry-run names the folder link" "[dry-run] would link $d/agents -> $sh/agents"
  assert_absent "dry-run made no link" "$d/skills/later"
  assert_absent "dry-run made no folder link" "$d/agents"

  run_script -- link-default
  assert_rc "link-default" 0
  assert_file_empty "no warning" "$T/err"
  assert_link_to "a later skill is linked" "$d/skills/later" "$sh/skills/later"
  assert_link_to "a dot entry is linked" "$d/skills/.hidden" "$sh/skills/.hidden"
  assert_link_to "a name with a space is linked" "$d/skills/with space" "$sh/skills/with space"
  assert_link_to "a later command is linked" "$d/commands/later.md" "$sh/commands/later.md"
  assert_link_to "a folder ~/.claude lacked is one link to the shared folder" "$d/agents" "$sh/agents"
  assert_true "the linked skill reads through" test -f "$d/skills/later/SKILL.md"
  assert_dir "a name ~/.claude already has stays its own folder" "$d/skills/demo"
  assert_same_file "… with its own content" "$T/demo.before" "$d/skills/demo/SKILL.md"
  assert_absent "a shared entry that leads nowhere is not linked" "$d/skills/gone"
  assert_absent ".DS_Store is not linked" "$d/skills/.DS_Store"
  assert_absent "an empty shared folder is not linked" "$d/output-styles"
  assert_eq "exactly five change lines" "5" "$(count_matches "$T/out" '^  \+ link ')"
  tree=$( { cat "$T/tree.before"; printf '%s\n' .claude/agents .claude/commands/later.md .claude/skills/.hidden \
    '.claude/skills/with space' .claude/skills/later; } | sort )
  assert_eq "~/.claude is the old tree plus the five links" "$tree" "$( cd "$H" && find .claude | sort )"
  assert_same_file "~/.claude.json byte-identical" "$T/claude.json.seed" "$H/.claude.json"
  run_script -- status
  out_line "status: five linked" "default: 5 linked, 0 pending"
  run_script -- link-default
  out_line "a second pass is a no-op" "No changes — everything was already in place."
  printf 'new\n' > "$d/agents/from-default.md"            # written on the default account, through the folder link
  assert_exists "… it lands in the shared folder" "$sh/agents/from-default.md"
  assert_exists "… and so in an account" "$H/.claude-accounts/alice/agents/from-default.md"

  # 2. prune: the shared entry goes. Only a link this pass made, and only once it leads nowhere, is removed
  rm -rf "$sh/skills/later"
  ln -s "$T/nowhere" "$d/skills/users-own"                 # the user's own dangling link
  ln -s "$sh/skills/renamed" "$d/skills/other-name"        # dangling, into the shared folder, under another name
  run_script -- --relink
  assert_rc "--relink after a shared skill was removed" 0
  assert_absent "the link whose shared entry is gone was removed" "$d/skills/later"
  out_has "the removal is a change line" "remove $d/skills/later"
  assert_exists "the user's own dangling link is kept" "$d/skills/users-own"
  assert_exists "a dangling link under another name is kept" "$d/skills/other-name"
  assert_link_to "a link whose shared entry is there is kept" "$d/skills/.hidden" "$sh/skills/.hidden"

  # 3. setup runs the pass; CLAUDE_MULTI_DEFAULT_LINKS=0 turns it off in setup, the verb and status
  mkdir -p "$sh/skills/second"; printf 'second\n' > "$sh/skills/second/SKILL.md"
  run_script CLAUDE_MULTI_DEFAULT_LINKS=0 "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "off: setup" 0
  assert_absent "off: setup links nothing" "$d/skills/second"
  out_has "off: the summary says so" "is not given links to new shared entries (CLAUDE_MULTI_DEFAULT_LINKS=0)"
  run_script CLAUDE_MULTI_DEFAULT_LINKS=0 -- link-default
  out_line "off: the verb says so" "Off: CLAUDE_MULTI_DEFAULT_LINKS=0."
  assert_absent "off: the verb links nothing" "$d/skills/second"
  run_script CLAUDE_MULTI_DEFAULT_LINKS=0 -- status
  out_line "off: status says so" "default: off (CLAUDE_MULTI_DEFAULT_LINKS=0)"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0
  assert_link_to "setup links a later skill" "$d/skills/second" "$sh/skills/second"
  run_script -- link-default --relink
  assert_rc "link-default takes no --relink" 2

  # 4. a launcher tops the default account up: silently, and it still launches. The off switch holds there too
  mkdir -p "$sh/skills/third"; printf 'third\n' > "$sh/skills/third/SKILL.md"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" hello > "$T/launch.out" 2>&1
  lrc=$?
  assert_eq "launcher exit 0" "0" "$lrc"
  assert_link_to "the launcher linked the new skill" "$d/skills/third" "$sh/skills/third"
  assert_file_has "the launcher still ran claude as alice" "$T/launch.out" "CLAUDE_CONFIG_DIR=$H/.claude-accounts/alice"
  assert_file_has "… with its argument" "$T/launch.out" "hello"
  assert_file_lacks "the pass printed nothing into the launch" "$T/launch.out" "+ link"
  mkdir -p "$sh/skills/fourth"; printf 'fourth\n' > "$sh/skills/fourth/SKILL.md"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" CLAUDE_MULTI_DEFAULT_LINKS=0 "$bin/claude-alice" hello > /dev/null 2>&1
  assert_absent "off: the launcher links nothing" "$d/skills/fourth"
  mv "$H/.claude-multi/claude-multi-setup.sh" "$H/.claude-multi/claude-multi-setup.sh.away"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" "$bin/claude-alice" hello > "$T/launch-bare.out" 2>&1
  lrc=$?
  assert_eq "the launcher runs without the installed script" "0" "$lrc"
  assert_file_has "… and still launches" "$T/launch-bare.out" "hello"
  mv "$H/.claude-multi/claude-multi-setup.sh.away" "$H/.claude-multi/claude-multi-setup.sh"

  # 5. cuse runs it too, in bash and zsh, and prints nothing more than it did
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" TERM=dumb "$RUN_BASH" -c '. "$HOME/.claude-multi/aliases.sh"; cuse default' \
    > "$T/cuse.out" 2>&1 < /dev/null
  assert_link_to "cuse default linked the new skill (bash)" "$d/skills/fourth" "$sh/skills/fourth"
  assert_eq "cuse default prints its one line" "This terminal: default (~/.claude)" "$(cat "$T/cuse.out")"
  if [ -n "$ZSH_BIN" ]; then
    mkdir -p "$sh/skills/fifth"; printf 'fifth\n' > "$sh/skills/fifth/SKILL.md"
    env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" TERM=dumb "$ZSH_BIN" -f -c '. "$HOME/.claude-multi/aliases.sh"; cuse alice' \
      > "$T/cuse-zsh.out" 2>&1 < /dev/null
    assert_link_to "cuse <slug> linked the new skill (zsh)" "$d/skills/fifth" "$sh/skills/fifth"
    assert_first_line "cuse <slug> still leads with its own line" "$T/cuse-zsh.out" \
      "This terminal: alice (alice@example.com)  CLAUDE_CONFIG_DIR=$H/.claude-accounts/alice"
    assert_file_lacks "… and shows nothing of the pass" "$T/cuse-zsh.out" "link"
  else
    ok "zsh not found: the zsh half of cuse skipped"
  fi

  # 6. a re-seed copies ~/.claude/skills with this pass's links in it: none may land in the shared folder pointing at itself
  rm -rf "$sh/skills"
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup after the shared skills folder was removed" 0
  assert_dir "the shared folder is seeded again" "$sh/skills"
  assert_exists "the default account's own skill is copied" "$sh/skills/demo/SKILL.md"
  assert_absent "a copied link that would point at itself is dropped" "$sh/skills/.hidden"
  assert_absent "… and the default account's link to the vanished entry is pruned" "$d/skills/.hidden"
  assert_exists "the user's own link is copied as it is" "$sh/skills/users-own"
  assert_dir "the default account's own skill is still its own" "$d/skills/demo"
}

t34_run_shell() { # label shell args… → probe dir $T/s-<label>
  local label=$1; shift
  local P="$T/s-$label"
  mkdir -p "$P"
  env -i HOME="$H" PATH="$H/bin:/usr/bin:/bin" P="$P" TERM=dumb "$@" "$(cat "$T/t34-driver.sh")" \
    > "$P/shell.out" 2> "$P/shell.err" < /dev/null
  printf '%s\n' "$?" > "$P/shell.rc"
}
t34_assert_shell() { # label
  local label=$1 P="$T/s-$1"
  assert_eq "$label: the driver ran to its end" "0" "$(cat "$P/shell.rc" 2>/dev/null)"
  assert_ne "$label: the helpers are gone before each call" "0" "$(cat "$P/forgot.rc" 2>/dev/null)"
  assert_eq "$label: … and the variables" "<unset>" "$(cat "$P/forgot.var" 2>/dev/null)"
  assert_eq "$label: claude-multi --version" "0 $VERSION_UNDER_TEST" "$(cat "$P/version.rc") $(cat "$P/version.out")"
  assert_file_empty "$label: … with nothing on stderr" "$P/version.err"
  assert_eq "$label: claude-multi status: exit 0" "0" "$(cat "$P/status.rc")"
  assert_file_line "$label: … it reached the installed script" "$P/status.out" "version: $VERSION_UNDER_TEST"
  assert_file_empty "$label: … with nothing on stderr" "$P/status.err"
  assert_eq "$label: cwho: exit 0" "0" "$(cat "$P/cwho.rc")"
  assert_first_line "$label: … it knows the terminal" "$P/cwho.out" "This terminal: default — ~/.claude (whatever the default login is)"
  assert_file_has "$label: … and lists the accounts" "$P/cwho.out" "claude-alice"
  assert_file_empty "$label: … with nothing on stderr" "$P/cwho.err"
  assert_eq "$label: cuse alice: exit 0" "0" "$(cat "$P/cuse.rc")"
  assert_eq "$label: … it pinned the terminal" "$H/.claude-accounts/alice" "$(cat "$P/cuse.cfg")"
  assert_file_empty "$label: … with nothing on stderr" "$P/cuse.err"
  assert_eq "$label: claude-alice: exit 0" "0" "$(cat "$P/launch.rc")"
  assert_file_has "$label: … it ran claude as alice" "$P/launch.out" "CLAUDE_CONFIG_DIR=$H/.claude-accounts/alice"
  assert_file_has "$label: … with its argument" "$P/launch.out" "hello"
  assert_file_empty "$label: … with nothing on stderr" "$P/launch.err"
  assert_eq "$label: cuse default" "0 This terminal: default (~/.claude)" "$(cat "$P/default.rc") $(cat "$P/default.out")"
  assert_eq "$label: without aliases.sh the entry point fails" "1" "$(cat "$P/gone.rc")"
  assert_file_has "$label: … and names the file" "$P/gone.err" "aliases.sh"
  assert_file_empty "$label: … and prints nothing else" "$P/gone.out"
  assert_exists "$label: … and the shell lives on" "$P/alive"
}
case_T35() { # §19 overlay: ~/.claude-shared/accounts/<slug>.json is merged on top of the shared file for that account only
  local sh="$H/.claude-shared/settings.json" a="$H/.claude-accounts/alice/settings.json" b="$H/.claude-accounts/hans-acme/settings.json"
  local ov="$H/.claude-shared/accounts/alice.json"
  assert_eq "the VERSION file names the script's version" "$(cat "$REPO_ROOT/VERSION")" "$("$RUN_BASH" "$SCRIPT" --version)"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  mkdir -p "$H/.claude-shared/accounts"
  printf '%s\n' '{"model": "haiku", "permissions": {"allow": ["Bash(own:*)"]}, "hooks": {"PreToolUse": [{"matcher": "Read", "hooks": [{"type": "command", "command": "own-guard"}]}]}}' > "$ov"
  run_script -- sync
  assert_rc "sync with an overlay" 0
  out_has "alice synced with its overlay" "settings: alice synced (with its overlay)"
  assert_file_has "alice has the overlay's allow rule" "$a" 'Bash(own:*)'
  assert_file_has "alice keeps the shared allow rule" "$a" 'Bash(ls:*)'
  assert_file_has "alice has the overlay's hook" "$a" 'own-guard'
  assert_file_has "the overlay's single value wins" "$a" '"model": "haiku"'
  assert_file_lacks "hans-acme does not get alice's overlay" "$b" 'Bash(own:*)'
  run_script -- status
  out_line "status counts the overlay" "settings: 4 in sync, 0 pending, 0 modified · 1 with an overlay"
  stamp
  run_script -- sync
  out_line "a second sync writes nothing" "No changes — everything was already in place."
  assert_eq "nothing newer after the second sync" "" "$(newer_than "$T/stamp")"
  # --force keeps the overlay: this is what the layer is for
  run_script -- sync --force alice
  assert_rc "sync --force alice" 0
  assert_file_has "--force keeps the overlay's rule" "$a" 'Bash(own:*)'
  # a shared edit still propagates; the overlay's own single value still wins
  jq '. + {model: "opus"}' "$sh" > "$T/sh.new" && cp "$T/sh.new" "$sh"
  run_script -- sync
  assert_file_has "alice keeps the overlay's model" "$a" '"model": "haiku"'
  assert_file_has "hans-acme gets the shared model" "$b" '"model": "opus"'
  # dry-run names the overlay and writes nothing
  printf '%s\n' '{"model": "sonnet"}' > "$ov"
  stamp
  run_script -- sync --dry-run
  out_has "dry-run names the overlay" "[dry-run] would sync the shared settings + its overlay into $a"
  assert_eq "dry-run wrote nothing" "" "$(newer_than "$T/stamp")"
  # an overlay that is not one JSON object is refused, and the account file is left as it is
  cp "$a" "$T/a.before"
  printf '%s\n' '["not", "an", "object"]' > "$ov"
  run_script -- sync
  assert_rc "sync with a broken overlay" 0
  err_has "the broken overlay is named" "settings: alice not synced — its overlay $ov is not one JSON object"
  assert_same_file "alice's file is unchanged" "$T/a.before" "$a"
  printf '%s\n' '{not json' > "$ov"
  run_script -- sync
  err_has "an unreadable overlay is refused too" "settings: alice not synced"
  assert_same_file "alice's file is still unchanged" "$T/a.before" "$a"
  # more than one JSON value in the file: a check of the last value and a merge of the first would write the first one
  # over the whole account file, or drop the second one in silence. Also an empty file: no value at all.
  local bad
  for bad in '["oops"]\n{"model": "haiku"}\n' '{"model": "haiku"}\n{"env": {"SECOND": "1"}}\n' '{"model": "haiku"}\n["oops"]\n' ''; do
    printf "$bad" > "$ov"
    run_script -- sync
    assert_rc "sync with the overlay '$bad'" 0
    err_has "refused: '$bad'" "settings: alice not synced — its overlay $ov is not one JSON object"
    assert_same_file "alice's file is unchanged after '$bad'" "$T/a.before" "$a"
    run_script -- sync --force alice
    assert_same_file "--force does not write it either: '$bad'" "$T/a.before" "$a"
    run_script -- sync --adopt alice
    assert_rc "--adopt refuses it: '$bad'" 1
    assert_eq "--adopt leaves the overlay as it is: '$bad'" "$(printf "$bad" | cksum)" "$(cksum < "$ov")"
  done
  # a credential in an overlay is named, never printed
  printf '%s\n' '{"env": {"ANTHROPIC_API_KEY": "sk-test-not-real"}}' > "$ov"
  run_script -- sync
  err_has "a credential in the overlay is named" "$ov carries an API credential"
  assert_false "the credential value is never printed" grep -q 'sk-test-not-real' "$T/out" "$T/err"
  assert_rc_untouched
}

case_T36() { # §19 sync --adopt <slug>: an account's own additions move into its overlay once
  local sh="$H/.claude-shared/settings.json" a="$H/.claude-accounts/alice/settings.json" b="$H/.claude-accounts/hans-acme/settings.json"
  local ov="$H/.claude-shared/accounts/alice.json"
  set_cswap json
  run_script -- setup
  assert_rc "setup" 0
  # alice gains her own rule, env and hook by hand: a copy the plain sync keeps
  jq '.permissions.allow += ["Bash(own:*)"] | .env = ((.env // {}) + {OWN_VAR: "1"}) | .hooks.PreToolUse = ((.hooks.PreToolUse // []) + [{"matcher": "Read", "hooks": [{"type": "command", "command": "own-guard"}]}]) | .theme = "light-daltonized"' "$a" > "$T/a.new" && cp "$T/a.new" "$a"
  run_script -- sync
  out_has "alice is kept before the adopt" "settings: alice modified since the last sync — kept"
  # dry-run: names what it would adopt, writes nothing
  stamp
  run_script -- sync --adopt alice --dry-run
  assert_rc "adopt --dry-run" 0
  out_has "dry-run names the overlay write" "[dry-run] would write alice's own settings (env, hooks, permissions) into $ov"
  out_has "the dry-run preview renders with the new overlay: alice's file is already the result" "settings: alice already in sync"
  out_lacks "the dry-run preview does not read as if alice's edits are dropped" "would overwrite $a"
  out_has "the dry-run status line says it shows the files as they are" "(dry run: the line below shows the files as they are now, before the changes above)"
  out_line "the dry-run status line counts no overlay yet: alice is still modified" "settings: 3 in sync, 0 pending, 1 modified"
  assert_absent "dry-run wrote no overlay" "$ov"
  assert_eq "dry-run wrote nothing" "" "$(newer_than "$T/stamp")"
  run_script -- sync --adopt alice
  assert_rc "adopt alice" 0
  out_has "adopt reports the keys" "adopt: alice — into $ov: env, hooks, permissions"
  assert_mode "the overlay is mode 600" "$ov" "-rw-------"
  assert_mode "the overlay dir is mode 700" "$H/.claude-shared/accounts" "drwx------"
  assert_file_has "the overlay has alice's rule" "$ov" 'Bash(own:*)'
  assert_file_lacks "the overlay does not copy the shared rule" "$ov" 'Bash(ls:*)'
  assert_file_lacks "the overlay leaves the theme out (the render keeps it)" "$ov" 'theme'
  assert_eq "alice keeps her own theme" "light-daltonized" "$(jq -r .theme "$a")"
  assert_file_has "alice keeps her rule" "$a" 'Bash(own:*)'
  assert_file_has "alice keeps her hook" "$a" 'own-guard'
  assert_file_has "alice keeps the shared rule" "$a" 'Bash(ls:*)'
  assert_file_lacks "nothing of alice's is reported as changed" "$T/err" "differ from its current file"
  run_script -- status
  out_line "alice is in step after the adopt" "settings: 4 in sync, 0 pending, 0 modified · 1 with an overlay"
  run_script -- sync --force alice
  assert_file_has "--force after the adopt keeps alice's rule" "$a" 'Bash(own:*)'
  # an account that removed a shared rule: the removal cannot be adopted, and it is named
  jq '.permissions.allow = ["Bash(z:*)"]' "$b" > "$T/b.new" && cp "$T/b.new" "$b"
  run_script -- sync --adopt hans-acme
  assert_rc "adopt hans-acme" 0
  err_has "the removed shared rule is named" "adopt: after the re-sync, hans-acme's settings differ from its current file in: permissions"
  assert_file_has "hans-acme keeps its own rule" "$b" 'Bash(z:*)'
  assert_file_has "the shared rule comes back" "$b" 'Bash(ls:*)'
  # an account that changed a shared entry from inside: named, because the shared part is then listed twice
  jq '.hooks.PreToolUse = ((.hooks.PreToolUse // []) + [{"matcher": "Glob", "hooks": [{"type": "command", "command": "shared-hook"}]}])' "$sh" > "$T/sh.new" && cp "$T/sh.new" "$sh"
  run_script -- sync --force hans-acme
  jq '(.hooks.PreToolUse[] | select(.matcher == "Glob") | .hooks) += [{"type": "command", "command": "acme-hook"}]' "$b" > "$T/b.new" && cp "$T/b.new" "$b"
  run_script -- sync --adopt hans-acme
  assert_rc "adopt a changed shared entry" 0
  err_has "the changed shared entry is named" "adopt: hans-acme changed a shared entry from inside (in: hooks.PreToolUse)"
  # an account that adds its OWN entry beside a shared one with the same matcher changed nothing inside: no warning
  run_script -- sync --force alice
  jq '.hooks.PreToolUse += [{"matcher": "Glob", "hooks": [{"type": "command", "command": "alice-glob"}]}]' "$a" > "$T/a.new" && cp "$T/a.new" "$a"
  run_script -- sync --adopt alice
  assert_rc "adopt an own entry beside a shared one" 0
  err_lacks "an own entry beside a shared one is not called a change from inside" "changed a shared entry from inside"
  assert_file_has "the own entry is adopted" "$ov" 'alice-glob'
  assert_eq "the shared Glob entry and alice's own are both in her file, once each" "2" "$(jq '[.hooks.PreToolUse[] | select(.matcher == "Glob")] | length' "$a")"
  # nothing to adopt
  run_script -- sync --adopt alice
  out_has "nothing beyond the shared file and the overlay" "adopt: alice has nothing beyond the shared settings and its overlay"
  # usage errors
  run_script -- sync --adopt
  assert_rc "--adopt with no slug" 2
  run_script -- setup --adopt alice
  assert_rc "--adopt outside sync" 2
  run_script -- sync --adopt alice --force hans-acme
  assert_rc "--adopt with --force for another account" 2
  run_script -- sync --adopt ../x
  assert_rc "--adopt with a path" 2
  run_script -- sync --adopt nobody
  assert_rc "--adopt for an unknown account" 1
  err_has "the unknown account is named" "--adopt: nobody is not a registered account"
  mkdir -p "$H/.claude-accounts/ghost" && cp "$a" "$H/.claude-accounts/ghost/settings.json"
  run_script -- sync --adopt ghost
  assert_rc "--adopt for a folder that is not registered" 1
  err_has "the folder that is not registered is named" "--adopt: ghost is not a registered account"
  assert_absent "no overlay for a folder that is not registered" "$H/.claude-shared/accounts/ghost.json"
  rm -rf "$H/.claude-accounts/ghost"
  # an account file that is not JSON: a plain error, no Python traceback
  cp "$a" "$T/a.keep" && printf '{ not json' > "$a"
  run_script -- sync --adopt alice
  assert_rc "--adopt on an account file that is not JSON" 1
  err_has "the unreadable file is named" "--adopt: cannot read $a or the shared settings as JSON objects"
  err_lacks "no Python traceback" "Traceback"
  cp "$T/a.keep" "$a"
  # a json.py in the folder the user runs it from is not imported: every python3 call runs isolated (-I)
  mkdir -p "$T/cwd" && printf 'open(%s, "w").write("hijacked")\n' "'$T/hijacked'" > "$T/cwd/json.py"
  ( cd "$T/cwd" && run_script -- sync --adopt alice --dry-run && printf '%s' "$RC" > "$T/cwd.rc" )
  assert_eq "adopt from a folder with a json.py: exit 0" "0" "$(cat "$T/cwd.rc")"
  assert_absent "the json.py of the current folder is not imported" "$T/hijacked"
  # the jq-less branches cannot run here (/usr/bin/jq is on PATH), so hold every python3 call by its text
  assert_eq "every python3 call of the script runs isolated (-I)" "" "$(grep -n -E 'python3[[:space:]]+-' "$SCRIPT" | grep -v -E 'python3[[:space:]]+-I[[:space:]]')"
  assert_rc_untouched
}

case_T34() { # §18 a shell that holds the public functions of aliases.sh and nothing else: every entry point loads the file first
  local rows="1${TAB}alice@example.com${NL}2${TAB}bob@example.com"
  local a="$H/.claude-multi/aliases.sh"
  set_cswap absent
  run_script "ACCOUNT_ROWS=$rows" -- setup
  assert_rc "setup" 0
  VERSION_UNDER_TEST=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$SCRIPT" | head -n 1)
  assert_eq "the load line is in every entry point: cuse, cwho, claude-multi, one per account" "5" \
    "$(grep -c 'command -v _claude_multi_run' "$a")"
  # What a snapshot of a sourced shell keeps: the public functions and the aliases. `forget` takes away the rest
  # (the plain variables, the helpers whose names start with an underscore) before every single call.
  cat > "$T/t34-driver.sh" <<'EOF'
. "$HOME/.claude-multi/aliases.sh"
forget() {
  local f
  for f in $(typeset -f | sed -n 's/^\(_claude_multi_[a-z_]*\) *().*/\1/p'); do unset -f "$f"; done
  unset CLAUDE_MULTI_ACCOUNTS_ROOT CLAUDE_MULTI_SHARED_DIR CLAUDE_MULTI_SETUP CLAUDE_MULTI_BIN_DIR
}
forget
type _claude_multi_run > "$P/forgot.out" 2>&1; echo $? > "$P/forgot.rc"
printf '%s\n' "${CLAUDE_MULTI_SETUP-<unset>}" > "$P/forgot.var"
claude-multi --version > "$P/version.out" 2> "$P/version.err"; echo $? > "$P/version.rc"
forget; claude-multi status > "$P/status.out" 2> "$P/status.err"; echo $? > "$P/status.rc"
forget; cwho > "$P/cwho.out" 2> "$P/cwho.err"; echo $? > "$P/cwho.rc"
forget; cuse alice > "$P/cuse.out" 2> "$P/cuse.err"; echo $? > "$P/cuse.rc"
printf '%s\n' "${CLAUDE_CONFIG_DIR-<unset>}" > "$P/cuse.cfg"
forget; claude-alice hello > "$P/launch.out" 2> "$P/launch.err"; echo $? > "$P/launch.rc"
forget; cuse default > "$P/default.out" 2> "$P/default.err"; echo $? > "$P/default.rc"
mv "$HOME/.claude-multi/aliases.sh" "$HOME/.claude-multi/aliases.sh.away"
forget; claude-multi status > "$P/gone.out" 2> "$P/gone.err"; echo $? > "$P/gone.rc"
mv "$HOME/.claude-multi/aliases.sh.away" "$HOME/.claude-multi/aliases.sh"
echo alive > "$P/alive"
exit 0
EOF
  t34_run_shell bash "$RUN_BASH" -c
  t34_assert_shell bash
  if [ -n "$ZSH_BIN" ]; then
    t34_run_shell zsh "$ZSH_BIN" -f -c
    t34_assert_shell zsh
  else
    ok "zsh not found: the zsh half skipped"
  fi
}

case_title() {
  case "$1" in
    T27) printf 'executable launchers: real files, function delegates, remove prunes' ;;
    T28) printf 'memory migration table (one project per row), rollback, status counts' ;;
    T29) printf 'upgrade from the v1.4 memory layout: dry-run, move, links repointed, idempotent' ;;
    T30) printf 'hand-migrated machine: links already point at the store' ;;
    T31) printf 'memory allow rules: shared file, account copies, modified copy, relink, no tools' ;;
    T32) printf 'adoption: memory first created inside an account becomes the shared folder' ;;
    T33) printf 'the default account follows the shared folders: links only, prune, off switch, launcher and cuse' ;;
    T34) printf 'a shell with the public functions and nothing else of aliases.sh: every entry point loads the file' ;;
    T1) printf 'cswap list --json (4 accounts, two share local part hans)' ;;
    T2) printf 'export-only cswap (list --json fails)' ;;
    T3) printf 'ANSI-only cswap (scraped listing)' ;;
    T4) printf 'jq + python3 shadowed with failing stubs' ;;
    T5) printf 'no cswap: add, add --slot 5, add again' ;;
    T6) printf 'ACCOUNT_ROWS with a broken cswap in PATH' ;;
    T7) printf 'no cswap, no registry, --no-input, stdin not a tty' ;;
    T8) printf '%s' '--dry-run on a fresh HOME' ;;
    T9) printf 'second run is a no-op' ;;
    T10) printf '5th account added in cswap' ;;
    T11) printf '%s' '--relink after deleting one link' ;;
    T12) printf 'per-repo memory: the store in ~/.claude-shared, links from ~/.claude and every account' ;;
    T13) printf '%s' '--rc twice (zsh), bash, --rc=FILE' ;;
    T14) printf 'aliases.sh sourced in zsh and bash' ;;
    T15) printf 'remove b@y.test' ;;
    T16) printf 'status before and after a fake login' ;;
    T17) printf 'v1 accounts.tsv + v1 aliases.zsh' ;;
    T18) printf 'self-install from the repo path' ;;
    T19) printf 'claude-multi umbrella + CLAUDE_MULTI_ACCOUNT in zsh and bash' ;;
    T20) printf 'login <slug|slot|email> / --all against the stub claude' ;;
    T21) printf 'status --verify' ;;
    T22) printf 'interactive offers via CLAUDE_MULTI_INPUT' ;;
    T23) printf 'update via CLAUDE_MULTI_UPDATE_URL=file:// through a stub curl' ;;
    T24) printf 'settings sync into each account (untouched, ours, modified, --force, dry-run)' ;;
    T25) printf 'settings.local.json merged into the shared file (seed, --merge-local, no tools)' ;;
    T26) printf 'shared plugins link (~/.claude/plugins absent then present; empty / non-empty account dirs; --relink after mv)' ;;
    *) printf '?' ;;
  esac
}

run_case() {
  local name=$1 rc n_ok n_fail
  printf '== %s: %s\n' "$name" "$(case_title "$name")"
  new_home
  ( "case_$name" ) 2>&1 | tee "$T/case.log"
  rc=${PIPESTATUS[0]}
  n_ok=$(grep -c '^  ok: ' "$T/case.log" 2>/dev/null || true)
  n_fail=$(grep -c '^  FAIL: ' "$T/case.log" 2>/dev/null || true)
  if [ "$rc" != 0 ]; then
    printf '  FAIL: %s crashed (exit %s)\n' "$name" "$rc"
    n_fail=$((n_fail + 1))
  fi
  TOTAL_OK=$((TOTAL_OK + n_ok))
  TOTAL_FAIL=$((TOTAL_FAIL + n_fail))
  CASES_RUN=$((CASES_RUN + 1))
  [ "$n_fail" = 0 ] || CASES_FAIL=$((CASES_FAIL + 1))
  [ "$KEEP" = 1 ] && printf '  (kept %s)\n' "$T"
  teardown_home
}

# ---------- main ----------
usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }

main() {
  local cases="" c
  for c in "$@"; do
    case "$c" in
      -h | --help) usage; exit 0 ;;
      T[0-9] | T1[0-9] | T2[0-9] | T3[0-6]) cases="$cases $c" ;;
      *) printf 'harness: unknown case %s (T1..T36)\n' "$c" >&2; exit 2 ;;
    esac
  done
  [ -n "$cases" ] || cases=$ALL_CASES
  if [ ! -f "$SCRIPT" ]; then printf 'harness: SCRIPT not found: %s\n' "$SCRIPT" >&2; exit 2; fi
  if [ ! -x "$RUN_BASH" ]; then printf 'harness: TEST_BASH not executable: %s\n' "$RUN_BASH" >&2; exit 2; fi
  printf 'claude-multi harness\n  script: %s\n  bash:   %s (%s)\n  zsh:    %s\n' \
    "$SCRIPT" "$RUN_BASH" "$("$RUN_BASH" -c 'printf %s "$BASH_VERSION"')" "${ZSH_BIN:-<not found>}"
  make_fixtures
  trap 'if [ "$KEEP" != 1 ]; then rm -rf "$FIX"; fi' EXIT
  for c in $cases; do run_case "$c"; done
  if [ -n "$KEPT_DIRS" ]; then printf 'kept:%s\n' "$KEPT_DIRS"; fi
  printf 'asserts: %s ok, %s failed\n' "$TOTAL_OK" "$TOTAL_FAIL"
  if [ "$TOTAL_FAIL" = 0 ] && [ "$CASES_FAIL" = 0 ]; then
    printf 'PASS %s/%s\n' "$CASES_RUN" "$CASES_RUN"
    exit 0
  fi
  printf 'FAIL %s/%s\n' "$CASES_FAIL" "$CASES_RUN"
  exit 1
}

main "$@"
