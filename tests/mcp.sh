#!/usr/bin/env bash
# script/mcp: list, install, versions, repin and the policy subcommands.
#
# Everything runs against fakes on PATH (sudo, claude, codex, curl, chezmoi) and scratch
# directories, so it needs neither root, the network nor a real agent CLI, and it never
# touches the real files in mcp/ or tests/fixtures/. The checks that move pins run in a
# temporary copy of the repository whose catalogue carries FIXED pins, so a real
# `script/mcp repin` (which moves the live ones) cannot turn this suite red.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || fail "jq is required by tests/mcp.sh (repin runs tests/agent-policy.sh and tests/update-report.sh)"
python3 -c 'import tomllib' 2>/dev/null || fail "python3 3.11+ (tomllib) is required by tests/mcp.sh"
[[ -x "$ROOT/script/mcp" ]] || fail "script/mcp is missing or not executable"
# The helper runs isolated (-I): no PYTHON* variables, user site directory or current directory.
# shellcheck disable=SC2016  # literal source text, not an expansion
refute_match 'python3 +"\$HELPER"' "$ROOT/script/mcp"
# shellcheck disable=SC2016
assert_match 'python3 -I "\$HELPER"' "$ROOT/script/mcp"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
REAL_SUMS="$(cksum "$ROOT/mcp/catalogue.json" "$ROOT"/tests/fixtures/agent-policy/*)"

BIN="$TMP/bin"
mkdir -p "$BIN" "$TMP/home"
cat >"$BIN/sudo" <<'SH'
#!/usr/bin/env bash
exec "$@"
SH
for agent in claude codex; do
  cat >"$BIN/$agent" <<'SH'
#!/usr/bin/env bash
agent="$(basename "$0")"
printf '%s\n' "$*" >>"$FAKE_DIR/$agent.log"
printf '<%s>' "$@" >>"$FAKE_DIR/$agent.argv"
printf '\n' >>"$FAKE_DIR/$agent.argv"
SH
done
cat >"$BIN/curl" <<'SH'
#!/usr/bin/env bash
url="${*: -1}"
file="$FAKE_DIR/fixtures/$(printf '%s' "$url" | tr '/:@' '___')"
[[ -f "$file" ]] || exit 22
cat "$file"
SH
cat >"$BIN/chezmoi" <<'SH'
#!/usr/bin/env bash
# Only the one question script/mcp asks: the recorded profiles.
[[ -z "${FAKE_NO_CHEZMOI:-}" && "$*" == *'.profiles'* ]] || exit 1
printf '%s' "${FAKE_PROFILES-core,dev,ai-agents}"
SH
chmod +x "$BIN"/*

export FAKE_DIR="$TMP/fake"
mkdir -p "$FAKE_DIR/fixtures"
export PATH="$BIN:$PATH"
export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export AGENT_POLICY_CLAUDE_DIR="$TMP/etc/claude-code"
export AGENT_POLICY_CODEX_DIR="$TMP/etc/codex"
export AGENT_POLICY_LOCAL="$TMP/local/mcp-local.json"
export AGENT_POLICY_ROOT_UID
AGENT_POLICY_ROOT_UID="$(id -u)"
export CLAUDE_CONFIG_FILE="$TMP/claude.json"
export CODEX_CONFIG_FILE="$TMP/codex.toml"
unset AGENT_POLICY_CATALOGUE FAKE_PROFILES FAKE_NO_CHEZMOI
CLAUDE_FILE="$AGENT_POLICY_CLAUDE_DIR/managed-settings.json"
DROPIN="$AGENT_POLICY_CLAUDE_DIR/managed-settings.d/50-local.json"
SUSPENDED="$AGENT_POLICY_CLAUDE_DIR/suspended"
CODEX_FILE="$AGENT_POLICY_CODEX_DIR/requirements.toml"

# A scratch copy of the repository, its pins fixed. Pins are set through the command's own
# helper, which rewrites the catalogue and both golden files together.
REPO="$TMP/repo"
mkdir -p "$REPO"
# Every directory the copied tests read (agent-policy and update-report), nothing else.
for dir in script tests mcp apt .github profiles homebrew; do
  cp -R "$ROOT/$dir" "$REPO/"
done
CAT="$REPO/mcp/catalogue.json"
GOLD="$REPO/tests/fixtures/agent-policy"
HELPER="$REPO/script/lib/mcp_catalogue.py"
[[ -f "$HELPER" ]] || fail "script/lib/mcp_catalogue.py is missing"
for pin in playwright=0.0.86 context7=4.9.1 fetch=2026.11.27 git=2026.11.27 sequential-thinking=2.2.0 slack=1.3.0 chrome-devtools=1.11.0; do
  python3 "$HELPER" set-version "$CAT" "${pin%%=*}" "${pin#*=}" --also "$GOLD/managed-settings.json" "$GOLD/requirements.toml"
done
bash "$REPO/tests/agent-policy.sh" >/dev/null || fail 'the fixture copy fails tests/agent-policy.sh'
MCP="$REPO/script/mcp"
cp "$CAT" "$TMP/cat.fixed"
cp "$GOLD/managed-settings.json" "$TMP/gold-claude.fixed"
cp "$GOLD/requirements.toml" "$TMP/gold-codex.fixed"

# Run a command, expect a non-zero exit and require its output to contain a string.
expect_failure() {
  local needle="$1"
  shift
  local out status=0
  out="$("$@" 2>&1)" || status=$?
  ((status != 0)) || fail "expected a failure from: $*"
  [[ "$out" == *"$needle"* ]] || fail "expected '$needle' in output of: $*
$out"
}
fixture() { # <url> <json>
  printf '%s\n' "$2" >"$FAKE_DIR/fixtures/$(printf '%s' "$1" | tr '/:@' '___')"
}
write_local() {
  mkdir -p "$TMP/local"
  printf '%s\n' "$1" >"$AGENT_POLICY_LOCAL"
}
write_claude() { printf '%s\n' "$1" >"$CLAUDE_CONFIG_FILE"; }
write_codex() { printf '%s\n' "$1" >"$CODEX_CONFIG_FILE"; }
calls() { # claude|codex: what the fake CLI was asked to do
  if [[ -f "$FAKE_DIR/$1.log" ]]; then cat "$FAKE_DIR/$1.log"; fi
}
reset_agents() { rm -f "${FAKE_DIR:?}"/*.log "${FAKE_DIR:?}"/*.argv; }
reset_policy() { rm -rf "${TMP:?}/etc" "${TMP:?}/local"; }
reset_all() {
  reset_policy
  reset_agents
  rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
}
GOOD='[ { "name": "bi-toolbox", "url": "http://127.0.0.1:5055/mcp" } ]'

fixture https://registry.npmjs.org/@playwright/mcp '{"dist-tags":{"latest":"0.0.90"}}'
fixture https://registry.npmjs.org/@upstash/context7-mcp '{"dist-tags":{"latest":"4.9.1"}}'
fixture https://pypi.org/pypi/mcp-server-fetch/json '{"info":{"version":"2026.12.1"}}'
# The other registry URLs are absent: curl fails for them, which is the "unknown" case.

# Usage.
expect_failure 'Usage: script/mcp' "$MCP"
expect_failure 'Usage: script/mcp' "$MCP" bogus
expect_failure 'Usage: script/mcp policy' "$MCP" policy bogus
expect_failure 'Name at least one MCP server' "$MCP" install

# --- list --------------------------------------------------------------------------------
reset_all
write_claude '{"mcpServers":{"atlassian":{"type":"http","url":"https://mcp.atlassian.com/v2/mcp"},"slack":{"type":"stdio","command":"npx","args":["-y","slack-mcp-server@1.3.0"]},"git":{"type":"stdio","command":"uvx","args":["mcp-server-git@0.0.1"]}}}'
write_codex '[mcp_servers.slack]
command = "npx"
args = ["-y", "slack-mcp-server@1.3.0"]

[mcp_servers.git]
command = "uvx"
args = ["mcp-server-git@0.0.1"]

[mcp_servers.playwright]
command = "npx"
args = ["-y", "@playwright/mcp@0.0.86"]'
write_local "$GOOD"
list_out="$("$MCP" list)"
[[ "$(sed -n 1p <<<"$list_out")" == $'NAME\tSOURCE\tORIGIN\tENTRY\tREGISTERED' ]] || fail 'list header is wrong'
((($(wc -l <<<"$list_out")) == 21)) || fail "list expected a header, 19 catalogue rows and 1 local row, got $(wc -l <<<"$list_out") lines"
grep -qE $'^playwright\tuser\tcatalogue\tnpx -y @playwright/mcp@0.0.86\tno/yes$' <<<"$list_out" || fail "list: playwright should be no/yes: $(grep playwright <<<"$list_out")"
grep -qE $'^atlassian\tuser\tcatalogue\thttps://mcp.atlassian.com/v2/mcp\tyes/no$' <<<"$list_out" || fail 'list: atlassian should be yes/no'
grep -qE $'^slack\tuser\tcatalogue\t.*\tyes/yes$' <<<"$list_out" || fail 'list: slack should be yes/yes'
grep -qE $'^git\tuser\tcatalogue\t.*\tdiffers/differs$' <<<"$list_out" || fail 'list: git should be differs/differs'
grep -qE $'^gmail\tconnector\tcatalogue\t.*\t-$' <<<"$list_out" || fail 'list: gmail should be -'
grep -qE $'^chrome-devtools\tplugin\tcatalogue\t.*\t-$' <<<"$list_out" || fail 'list: a plugin row should be -'
grep -qE $'^bi-toolbox\tuser\tlocal\thttp://127.0.0.1:5055/mcp\tno/no$' <<<"$list_out" || fail 'list: the local row is wrong'
write_claude '{"mcpServers":{"atlassian":{"type":"http","url":"https://other.example/mcp"}}}'
write_codex '[mcp_servers.atlassian]
url = "https://other.example/mcp"'
grep -qE $'^atlassian\t.*\tdiffers/differs$' <<<"$("$MCP" list)" || fail 'list: atlassian with another URL should be differs/differs'
rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
grep -qE $'^playwright\t.*\tno/no$' <<<"$("$MCP" list)" || fail 'list without config files should say no/no'
# A Codex config that does not parse is "no", not a crash.
write_codex 'this is = = not toml'
grep -qE $'^playwright\t.*\tno/no$' <<<"$("$MCP" list)" || fail 'list with an unparsable Codex config should say no'
rm -f "$CODEX_CONFIG_FILE"
# A local file the operator does not own alone is refused, as agent-policy refuses it.
chmod 666 "$AGENT_POLICY_LOCAL"
expect_failure 'is writable by group or others' "$MCP" list
rm -f "$AGENT_POLICY_LOCAL"
# An unpinned local resolver entry still makes eight fields, '-' for what it lacks: bash's read
# collapses adjacent tabs, so an empty field would shift ORIGIN into VERSION.
write_local '[ { "name": "bi-unpinned", "command": ["npx", "-y", "bi-tool"] }, { "name": "bi-scoped", "command": ["npx", "-y", "@scope/bi-tool"] } ]'
rows="$(python3 -I "$HELPER" rows "$AGENT_POLICY_LOCAL" --local)"
[[ "$rows" == $'bi-unpinned\tuser\tcommand\tnpx -y bi-tool\tnpm\tbi-tool\t-\tlocal\nbi-scoped\tuser\tcommand\tnpx -y @scope/bi-tool\tnpm\t@scope/bi-tool\t-\tlocal' ]] ||
  fail "helper rows for unpinned local entries: $rows"
grep -qE $'^bi-unpinned\tuser\tlocal\tnpx -y bi-tool\tno/no$' <<<"$("$MCP" list)" || fail 'list: an unpinned local row shifted its fields'
# A name is matched whole: a trailing newline is not a valid name.
write_local '[ { "name": "bi\n", "url": "http://127.0.0.1:5055/mcp" } ]'
expect_failure 'must match' "$MCP" list
rm -f "$AGENT_POLICY_LOCAL"

# --- install -----------------------------------------------------------------------------
reset_all
expect_failure 'playwright is not in the installed policy; run script/mcp policy apply first.' "$MCP" install playwright
[[ -z "$(calls claude)$(calls codex)" ]] || fail 'install called an agent although the policy is not installed'

"$MCP" policy apply >/dev/null 2>&1
[[ -f "$CLAUDE_FILE" && -f "$CODEX_FILE" ]] || fail 'policy apply did not install the fixture policy'
expect_failure 'gmail is brought by claude.ai; there is nothing to install.' "$MCP" install gmail
expect_failure 'chrome-devtools is brought by its plugin; there is nothing to install.' "$MCP" install chrome-devtools
expect_failure "context7-remote is brought by a project's .mcp.json; there is nothing to install." "$MCP" install context7-remote
expect_failure 'Unknown MCP server: nonesuch' "$MCP" install nonesuch
[[ -z "$(calls claude)$(calls codex)" ]] || fail 'install called an agent for a name it cannot install'

# A fresh registration reaches both agents, with the command intact.
"$MCP" install playwright >/dev/null
[[ "$(calls claude)" == 'mcp add -s user playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "claude ran: $(calls claude)"
[[ "$(calls codex)" == 'mcp add playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "codex ran: $(calls codex)"
# A URL entry.
reset_agents
"$MCP" install atlassian >/dev/null
[[ "$(calls claude)" == 'mcp add --transport http -s user atlassian https://mcp.atlassian.com/v2/mcp' ]] || fail "claude ran: $(calls claude)"
[[ "$(calls codex)" == 'mcp add atlassian --url https://mcp.atlassian.com/v2/mcp' ]] || fail "codex ran: $(calls codex)"
# Registered differently in Claude Code only: remove then add there, a plain add in Codex.
reset_agents
write_claude '{"mcpServers":{"playwright":{"type":"stdio","command":"npx","args":["-y","@playwright/mcp@0.0.1"]}}}'
"$MCP" install playwright >/dev/null
[[ "$(calls claude)" == $'mcp remove -s user playwright\nmcp add -s user playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "claude over a different registration ran: $(calls claude)"
[[ "$(calls codex)" == 'mcp add playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "codex ran: $(calls codex)"
# Registered differently in Codex only.
reset_agents
write_claude '{"mcpServers":{"playwright":{"type":"stdio","command":"npx","args":["-y","@playwright/mcp@0.0.86"]}}}'
write_codex '[mcp_servers.playwright]
command = "npx"
args = ["-y", "@playwright/mcp@0.0.1"]'
"$MCP" install playwright >/dev/null
[[ -z "$(calls claude)" ]] || fail "claude was called although its registration is equal: $(calls claude)"
[[ "$(calls codex)" == $'mcp remove playwright\nmcp add playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "codex over a different registration ran: $(calls codex)"
# Equal in both: no call.
reset_agents
write_codex '[mcp_servers.playwright]
command = "npx"
args = ["-y", "@playwright/mcp@0.0.86"]'
"$MCP" install playwright >/dev/null
[[ -z "$(calls claude)$(calls codex)" ]] || fail 'install called an agent although both registrations are equal'
# Not in Claude Code's installed policy, by content rather than by name.
reset_agents
python3 - "$CLAUDE_FILE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
open(path, "w").write(text.replace("@playwright/mcp@0.0.86", "@playwright/mcp@0.0.1"))
PY
expect_failure 'playwright is not in the installed policy' "$MCP" install playwright
[[ -z "$(calls claude)$(calls codex)" ]] || fail "install called an agent although Claude Code's policy lacks the entry"
"$MCP" policy apply >/dev/null 2>&1
# Not in Codex's installed policy either: a disabled entry is never registered.
python3 - "$CODEX_FILE" <<'PY'
import sys

path = sys.argv[1]
text = open(path).read()
open(path, "w").write(text.replace('value = "@playwright/mcp@0.0.86"', 'value = "@playwright/mcp@0.0.1"'))
PY
expect_failure 'playwright is not in the installed policy' "$MCP" install playwright
[[ -z "$(calls claude)$(calls codex)" ]] || fail "install called an agent although Codex's policy lacks the entry"
"$MCP" policy apply >/dev/null 2>&1

# --all installs the user-source entries only.
reset_agents
rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
"$MCP" install --all >/dev/null
((($(grep -c '^mcp add ' <<<"$(calls claude)")) == 7)) || fail "install --all expected 7 claude adds, got: $(calls claude)"
((($(grep -c '^mcp add ' <<<"$(calls codex)")) == 7)) || fail "install --all expected 7 codex adds, got: $(calls codex)"
[[ "$(calls claude)$(calls codex)" != *gmail* ]] || fail 'install --all touched a connector'

# A local entry needs the drop-in and the Codex local section.
reset_agents
rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
write_local "$GOOD"
expect_failure 'bi-toolbox is not in the installed policy' "$MCP" install bi-toolbox
"$MCP" policy apply >/dev/null 2>&1
"$MCP" install bi-toolbox >/dev/null
[[ "$(calls claude)" == 'mcp add --transport http -s user bi-toolbox http://127.0.0.1:5055/mcp' ]] || fail "claude ran: $(calls claude)"
[[ "$(calls codex)" == 'mcp add bi-toolbox --url http://127.0.0.1:5055/mcp' ]] || fail "codex ran: $(calls codex)"
reset_agents
rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
"$MCP" install --all >/dev/null
[[ "$(calls claude)" == *bi-toolbox* && "$(calls codex)" == *bi-toolbox* ]] || fail 'install --all skipped the local entry'

# An argument with a space stays one argument: registered whole, compared as a list.
reset_agents
write_local '[ { "name": "spaced", "command": ["node", "/home/x/My Projects/s.js"] } ]'
"$MCP" policy apply >/dev/null 2>&1
rm -f "$CLAUDE_CONFIG_FILE" "$CODEX_CONFIG_FILE"
"$MCP" install spaced >/dev/null
[[ "$(cat "$FAKE_DIR/claude.argv")" == '<mcp><add><-s><user><spaced><--><node></home/x/My Projects/s.js>' ]] || fail "claude split an argument: $(cat "$FAKE_DIR/claude.argv")"
[[ "$(cat "$FAKE_DIR/codex.argv")" == '<mcp><add><spaced><--><node></home/x/My Projects/s.js>' ]] || fail "codex split an argument: $(cat "$FAKE_DIR/codex.argv")"
write_claude '{"mcpServers":{"spaced":{"type":"stdio","command":"node","args":["/home/x/My Projects/s.js"]}}}'
write_codex '[mcp_servers.spaced]
command = "node"
args = ["/home/x/My Projects/s.js"]'
grep -qE $'^spaced\t.*\tyes/yes$' <<<"$("$MCP" list)" || fail 'list: a registered spaced argument should be yes/yes'
reset_agents
"$MCP" install spaced >/dev/null
[[ -z "$(calls claude)$(calls codex)" ]] || fail 'install re-registered an equal command with a space'
write_claude '{"mcpServers":{"spaced":{"type":"stdio","command":"node","args":["/home/x/My","Projects/s.js"]}}}'
write_codex '[mcp_servers.spaced]
command = "node"
args = ["/home/x/My", "Projects/s.js"]'
grep -qE $'^spaced\t.*\tdiffers/differs$' <<<"$("$MCP" list)" || fail 'list: a re-split command must be differs, not yes'
reset_policy

# The profiles decide which agents are targeted: no ai-agents, no Claude Code; no dev, no Codex.
reset_all
FAKE_PROFILES=core,dev "$MCP" policy apply >/dev/null 2>&1
FAKE_PROFILES=core,dev "$MCP" install playwright >/dev/null
[[ -z "$(calls claude)" && "$(calls codex)" == 'mcp add playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail "dev alone should register with Codex only: claude=$(calls claude) codex=$(calls codex)"
reset_all
FAKE_PROFILES=core,ai-agents "$MCP" policy apply >/dev/null 2>&1
FAKE_PROFILES=core,ai-agents "$MCP" install playwright >/dev/null
[[ -z "$(calls codex)" && "$(calls claude)" == 'mcp add -s user playwright -- npx -y @playwright/mcp@0.0.86' ]] || fail 'ai-agents alone should register with Claude Code only'
expect_failure 'Neither ai-agents (Claude Code) nor dev (Codex) is selected' env FAKE_PROFILES=core "$MCP" install playwright
# A targeted agent whose CLI is absent is skipped with a warning; with none, nothing to do.
# The machine running this may have the real CLIs, so the run gets a PATH of its own: the
# tools the scripts use, linked in, and only the fake agent CLIs this case chooses.
MINBIN="$TMP/minbin"
mkdir -p "$MINBIN"
for tool in bash env python3 cat diff cmp mktemp sed date mv cp rm ls chmod find grep dirname basename tr tail head wc sort install mkdir readlink uname id stat sha256sum shasum curl printf; do
  path="$(command -v "$tool" 2>/dev/null || true)"
  [[ "$path" == /* && ! -e "$MINBIN/$tool" ]] && ln -s "$path" "$MINBIN/$tool"
done
ln -s "$BIN/sudo" "$MINBIN/sudo"
ln -s "$BIN/chezmoi" "$MINBIN/chezmoi"
reset_all
"$MCP" policy apply >/dev/null 2>&1
ln -s "$BIN/codex" "$MINBIN/codex"
out="$(PATH="$MINBIN" "$MCP" install playwright 2>&1)"
[[ "$out" == *'claude is not installed'* && -z "$(calls claude)" && -n "$(calls codex)" ]] || fail "a missing claude should be skipped with a warning: $out"
rm -f "$MINBIN/codex"
expect_failure 'neither the claude nor the codex CLI is installed' env PATH="$MINBIN" "$MCP" install playwright
reset_all
FAKE_PROFILES=core,dev PATH="$MINBIN" "$MCP" policy apply >/dev/null 2>&1
expect_failure 'the codex CLI is not installed' env FAKE_PROFILES=core,dev PATH="$MINBIN" "$MCP" install playwright

# --- versions ----------------------------------------------------------------------------
reset_all
write_local "$GOOD"
ver_out="$("$MCP" versions)"
grep -qxF 'behind   playwright 0.0.86 -> 0.0.90' <<<"$ver_out" || fail "versions: playwright is behind: $ver_out"
grep -qxF 'current  context7 4.9.1' <<<"$ver_out" || fail 'versions: context7 is current'
grep -qxF 'behind   fetch 2026.11.27 -> 2026.12.1' <<<"$ver_out" || fail 'versions: fetch is behind (PyPI)'
grep -qxF 'unknown  git 2026.11.27 (registry unreachable)' <<<"$ver_out" || fail 'versions: git is unknown'
grep -qxF 'no pin   atlassian (url)' <<<"$ver_out" || fail 'versions: atlassian has no pin'
grep -qxF 'unknown  chrome-devtools 1.11.0 (registry unreachable) (pin follows the plugin)' <<<"$ver_out" || fail "versions: chrome-devtools suffix: $(grep chrome <<<"$ver_out")"
grep -qxF 'no pin   github (url) (pin follows the plugin)' <<<"$ver_out" || fail 'versions: a plugin URL entry'
grep -qxF 'no pin   gmail (url)' <<<"$ver_out" || fail 'versions: a connector URL entry'
grep -qxF 'no pin   bi-toolbox (url)' <<<"$ver_out" || fail 'versions: the local entry'
fixture https://registry.npmjs.org/chrome-devtools-mcp '{"dist-tags":{"latest":"1.11.0"}}'
grep -qxF 'current  chrome-devtools 1.11.0 (pin follows the plugin)' <<<"$("$MCP" versions)" || fail 'versions: chrome-devtools current line'
rm -f "$AGENT_POLICY_LOCAL"

# --- the helper's set-version: validate before writing -----------------------------------
SV="$TMP/sv"
mkdir -p "$SV"
cp "$TMP/cat.fixed" "$SV/catalogue.json"
for bad in 'latest' '' ' 1.0' '1.0 ' $'1.0\n' '@1.0' '1.0@2'; do
  status=0
  python3 "$HELPER" set-version "$SV/catalogue.json" playwright "$bad" >/dev/null 2>&1 || status=$?
  ((status != 0)) || fail "set-version accepted the version $(printf '%q' "$bad")"
  cmp -s "$SV/catalogue.json" "$TMP/cat.fixed" || fail "set-version changed the file for the version $(printf '%q' "$bad")"
done
status=0
python3 "$HELPER" set-version "$SV/catalogue.json" atlassian 1.0 >/dev/null 2>&1 || status=$?
((status != 0)) || fail 'set-version pinned a URL entry'
cmp -s "$SV/catalogue.json" "$TMP/cat.fixed" || fail 'set-version changed the file for a URL entry'
# A golden file that does not carry the pin stops the whole change before anything is written.
printf '[]\n' >"$SV/empty-golden"
status=0
python3 "$HELPER" set-version "$SV/catalogue.json" playwright 0.0.90 --also "$SV/empty-golden" >/dev/null 2>&1 || status=$?
((status != 0)) || fail 'set-version accepted a golden file without the pin'
cmp -s "$SV/catalogue.json" "$TMP/cat.fixed" || fail 'set-version wrote the catalogue although a golden file lacked the pin'

# --- repin, against the scratch copy -----------------------------------------------------
reset_all
before="$(cat "$CAT")"
"$MCP" repin --dry-run playwright >"$TMP/dry.out"
grep -q 'playwright 0.0.86 -> 0.0.90' "$TMP/dry.out" || fail 'repin --dry-run does not show the change'
cmp -s "$CAT" "$TMP/cat.fixed" || fail 'repin --dry-run changed the catalogue'
{ cmp -s "$GOLD/managed-settings.json" "$TMP/gold-claude.fixed" && cmp -s "$GOLD/requirements.toml" "$TMP/gold-codex.fixed"; } || fail 'repin --dry-run changed a golden file'

"$MCP" repin playwright >"$TMP/repin.out"
grep -qF '"@playwright/mcp@0.0.90"' "$CAT" || fail 'repin did not rewrite the playwright pin'
# Parsed JSON: the repinned catalogue is the original with exactly one argument changed.
printf '%s\n' "$before" >"$TMP/cat.original"
python3 - "$TMP/cat.original" "$CAT" <<'PY' || fail 'repin changed more than the playwright version'
import json
import sys

old = json.load(open(sys.argv[1]))
new = json.load(open(sys.argv[2]))
for entry in old:
    if entry["name"] == "playwright":
        entry["command"] = [a.replace("@playwright/mcp@0.0.86", "@playwright/mcp@0.0.90") for a in entry["command"]]
if old != new or new[9]["command"][-1] != "@playwright/mcp@0.0.90":
    sys.exit(1)
PY
[[ "$(sed -n 11p "$CAT")" == '  { "name": "playwright", "source": "user", "command": ["npx", "-y", "@playwright/mcp@0.0.90"] },' ]] || fail "repin changed the catalogue formatting: $(sed -n 11p "$CAT")"
[[ "$(wc -l <"$CAT")" -eq "$(wc -l <"$TMP/cat.fixed")" ]] || fail 'repin changed the catalogue line count'
# Both golden files carry the new pin and nothing else changed, and the repository's own
# test (which compares the script's real render with them) passed inside the repin.
diff "$TMP/gold-claude.fixed" "$GOLD/managed-settings.json" >"$TMP/gold-claude.diff" || true
{ [[ "$(grep -c '^[<>]' "$TMP/gold-claude.diff")" -eq 2 ]] && [[ "$(grep -c '0.0.90' "$GOLD/managed-settings.json")" -eq 1 ]]; } || fail 'repin did not move the pin in the Claude Code golden file, only'
diff "$TMP/gold-codex.fixed" "$GOLD/requirements.toml" >"$TMP/gold-codex.diff" || true
{ [[ "$(grep -c '^[<>]' "$TMP/gold-codex.diff")" -eq 2 ]] && [[ "$(grep -c '0.0.90' "$GOLD/requirements.toml")" -eq 1 ]]; } || fail 'repin did not move the pin in the Codex golden file, only'
grep -qxF 'Make the same change in setup-dev-mac (mcp/catalogue.json) and setup-dev-win (mcp\catalogue.json):' "$TMP/repin.out" || fail 'repin footer is missing'
grep -qxF '  playwright 0.0.86 -> 0.0.90' "$TMP/repin.out" || fail 'repin footer line is missing'
grep -qxF 'Next: commit, then script/mcp policy apply && script/mcp install playwright' "$TMP/repin.out" || fail 'repin Next line is missing'

# A scoped package keeps its scope.
fixture https://registry.npmjs.org/@upstash/context7-mcp '{"dist-tags":{"latest":"4.10.0"}}'
"$MCP" repin context7 >/dev/null
grep -qF '"@upstash/context7-mcp@4.10.0"' "$CAT" || fail 'repin mangled the scoped package'
grep -qF '"@upstash/context7-mcp@4.10.0"' "$GOLD/managed-settings.json" || fail 'repin did not move the scoped pin in the golden file'
[[ "$(cksum "$ROOT/mcp/catalogue.json" "$ROOT"/tests/fixtures/agent-policy/*)" == "$REAL_SUMS" ]] || fail 'the real files were modified by a repin test'

# Refusals.
expect_failure "chrome-devtools's pin follows its plugin" "$MCP" repin chrome-devtools
expect_failure 'atlassian has no version to pin' "$MCP" repin atlassian
expect_failure 'Unknown MCP server: nonesuch' "$MCP" repin nonesuch
write_local '[ { "name": "mine", "command": ["uvx", "tool@1.0"] } ]'
expect_failure "mine is machine-local; edit $AGENT_POLICY_LOCAL" "$MCP" repin mine
rm -f "$AGENT_POLICY_LOCAL"
expect_failure 'git: the pypi registry could not be reached; nothing was changed.' "$MCP" repin git
"$MCP" repin --all --dry-run >"$TMP/all.out"
grep -q '^  fetch 2026.11.27 -> 2026.12.1$' "$TMP/all.out" || fail 'repin --all missed fetch'

# Failure paths restore all three files byte for byte.
cp "$CAT" "$TMP/cat.before"
cp "$GOLD/managed-settings.json" "$TMP/claude.before"
cp "$GOLD/requirements.toml" "$TMP/codex.before"
restored() { # <label>
  cmp -s "$CAT" "$TMP/cat.before" || fail "$1 left the catalogue changed"
  cmp -s "$GOLD/managed-settings.json" "$TMP/claude.before" || fail "$1 left the Claude Code golden file changed"
  cmp -s "$GOLD/requirements.toml" "$TMP/codex.before" || fail "$1 left the Codex golden file changed"
}
cp "$REPO/tests/agent-policy.sh" "$TMP/policy-test.orig"
printf '#!/usr/bin/env bash\nexit 1\n' >"$REPO/tests/agent-policy.sh"
fixture https://registry.npmjs.org/@playwright/mcp '{"dist-tags":{"latest":"0.0.91"}}'
expect_failure 'were restored' "$MCP" repin playwright
restored 'a failed validation'
cp "$TMP/policy-test.orig" "$REPO/tests/agent-policy.sh"

# set-version fails for the second name, after the first was already rewritten.
REAL_PY="$(command -v python3)"
mkdir -p "$TMP/failbin"
cat >"$TMP/failbin/python3" <<SH
#!/usr/bin/env bash
if [[ "\$*" == *set-version*fetch* ]]; then exit 3; fi
exec "$REAL_PY" "\$@"
SH
chmod +x "$TMP/failbin/python3"
status=0
out="$(PATH="$TMP/failbin:$PATH" "$MCP" repin playwright fetch 2>&1)" || status=$?
((status != 0)) || fail 'repin succeeded although a set-version failed'
[[ "$out" == *'were restored'* ]] || fail "repin did not report the restore: $out"
restored 'a failed set-version'

# A restore that fails is reported as such, and the backup is kept rather than deleted.
mkdir -p "$TMP/cpfail"
REAL_CP="$(command -v cp)"
cat >"$TMP/cpfail/cp" <<SH
#!/usr/bin/env bash
if [[ "\${*: -1}" == *.restore ]]; then exit 1; fi
exec "$REAL_CP" "\$@"
SH
chmod +x "$TMP/cpfail/cp"
printf '#!/usr/bin/env bash\nexit 1\n' >"$REPO/tests/agent-policy.sh"
status=0
out="$(PATH="$TMP/cpfail:$PATH" "$MCP" repin playwright 2>&1)" || status=$?
((status != 0)) || fail 'repin succeeded although its validation failed'
[[ "$out" != *'were restored'* ]] || fail "repin claimed a restore that failed: $out"
kept_re='could not be restored; the originals are in ([^ ]+) [(]'
[[ "$out" =~ $kept_re ]] || fail "repin did not name the kept backup: $out"
backup="${BASH_REMATCH[1]}"
cmp -s "$backup/catalogue.json" "$TMP/cat.before" || fail 'the kept backup is not the original catalogue'
cmp -s "$backup/managed-settings.json" "$TMP/claude.before" || fail 'the kept backup is not the original Claude Code golden file'
cmp -s "$backup/requirements.toml" "$TMP/codex.before" || fail 'the kept backup is not the original Codex golden file'
rm -rf "${backup:?}"
cp "$TMP/cat.before" "$CAT"
cp "$TMP/claude.before" "$GOLD/managed-settings.json"
cp "$TMP/codex.before" "$GOLD/requirements.toml"
rm -f "$CAT.restore" "${GOLD:?}"/*.restore "${GOLD:?}"/*.new
cp "$TMP/policy-test.orig" "$REPO/tests/agent-policy.sh"

# An interrupt mid-repin restores every file before the backup is cleaned up. The repository
# test stands in for the slow step: it signals its parent, the repin, and fails.
# shellcheck disable=SC2016  # the stand-in's own source, expanded when it runs
printf '#!/usr/bin/env bash\nkill -TERM "$PPID"\nexit 3\n' >"$REPO/tests/agent-policy.sh"
status=0
out="$("$MCP" repin playwright 2>&1)" || status=$?
((status != 0)) || fail 'an interrupted repin exited 0'
[[ "$out" == *'Interrupted'*'were restored'* ]] || fail "an interrupted repin did not report the restore: $out"
restored 'an interrupted repin'
cp "$TMP/policy-test.orig" "$REPO/tests/agent-policy.sh"
# Nothing in the repository directories is left behind.
[[ -z "$(find "$REPO/mcp" "$GOLD" \( -name '*.new' -o -name '*.restore' -o -name '.mcp-catalogue-*' \))" ]] || fail 'repin left a temporary file behind'

# Two names: the Next line names both, on one line.
"$MCP" repin playwright fetch >"$TMP/repin2.out"
grep -qxF 'Next: commit, then script/mcp policy apply && script/mcp install playwright fetch' "$TMP/repin2.out" ||
  fail "repin of two names printed: $(cat "$TMP/repin2.out")"
((($(grep -c '^Next:' "$TMP/repin2.out")) == 1)) || fail 'repin of two names printed more than one Next line'
grep -qF '"mcp-server-fetch@2026.12.1"' "$CAT" || fail 'repin did not move the PyPI pin'
[[ "$(cksum "$ROOT/mcp/catalogue.json" "$ROOT"/tests/fixtures/agent-policy/*)" == "$REAL_SUMS" ]] || fail 'the real files were modified by a repin test'
# A real repin leaves the suite green: the tests that read the live catalogue still pass in
# the copy after pins have moved, including ones update-report's cases once hard-coded.
fixture 'https://registry.npmjs.org/@modelcontextprotocol/server-sequential-thinking' '{"dist-tags":{"latest":"3.0.0"}}'
"$MCP" repin sequential-thinking >/dev/null
grep -qF 'server-sequential-thinking@3.0.0"' "$CAT" || fail 'repin did not move sequential-thinking'
for check in agent-policy update-report; do
  bash "$REPO/tests/$check.sh" >/dev/null 2>&1 || fail "tests/$check.sh fails in the copy after a repin"
done
# And a repin whose result would turn one of them red is rolled back.
printf '#!/usr/bin/env bash\nexit 1\n' >"$REPO/tests/update-report.sh"
cp "$CAT" "$TMP/cat.before"
fixture https://registry.npmjs.org/slack-mcp-server '{"dist-tags":{"latest":"9.0.0"}}'
expect_failure 'failed tests/update-report.sh' "$MCP" repin slack
cmp -s "$CAT" "$TMP/cat.before" || fail 'a repin that failed tests/update-report.sh was not rolled back'
cp "$ROOT/tests/update-report.sh" "$REPO/tests/update-report.sh"
cp "$TMP/cat.fixed" "$CAT"
cp "$TMP/gold-claude.fixed" "$GOLD/managed-settings.json"
cp "$TMP/gold-codex.fixed" "$GOLD/requirements.toml"

# --- policy ------------------------------------------------------------------------------
reset_all
expect_failure 'No Claude Code MCP policy is installed; nothing to suspend.' "$MCP" policy suspend
expect_failure 'The Claude Code MCP policy is not suspended.' "$MCP" policy resume
expect_failure 'run ./bootstrap apply' env FAKE_NO_CHEZMOI=1 "$MCP" policy verify
"$MCP" policy apply >/dev/null 2>&1
cmp -s "$CLAUDE_FILE" "$GOLD/managed-settings.json" || fail 'policy apply did not install the Claude Code render'
cmp -s "$CODEX_FILE" "$GOLD/requirements.toml" || fail 'policy apply did not install the Codex render'
"$MCP" policy verify >/dev/null || fail 'policy verify failed after apply'
diff_out="$("$MCP" policy diff)"
[[ "$diff_out" == *'matches'* ]] || fail "policy diff did not say the installed policy matches: $diff_out"
# The diff renders into a scratch tree you own, so it needs no test override to get past
# agent-policy's check of the policy directories' owner.
diff_out="$(env -u AGENT_POLICY_ROOT_UID "$MCP" policy diff)" || fail "policy diff without AGENT_POLICY_ROOT_UID failed: $diff_out"
[[ "$diff_out" == *'matches'* ]] || fail "policy diff without AGENT_POLICY_ROOT_UID: $diff_out"
printf 'edited\n' >>"$CLAUDE_FILE"
expect_failure 'drift' "$MCP" policy verify
diff_out="$("$MCP" policy diff)"
grep -qxF '+edited' <<<"$diff_out" || grep -qxF -- '-edited' <<<"$diff_out" || fail "policy diff did not show the installed difference: $diff_out"
[[ "$(tail -n1 "$CLAUDE_FILE")" == edited ]] || fail 'policy diff changed the installed file'
"$MCP" policy apply >/dev/null 2>&1
"$MCP" policy verify >/dev/null || fail 'policy verify failed after re-apply'
# The diff includes the machine-local drop-in and Codex section, and installs nothing.
write_local "$GOOD"
diff_out="$("$MCP" policy diff)"
grep -qF '+    { "serverUrl": "http://127.0.0.1:5055/mcp" }' <<<"$diff_out" || fail "policy diff did not show the new drop-in: $diff_out"
[[ ! -e "$DROPIN" ]] || fail 'policy diff installed the drop-in'
"$MCP" policy apply >/dev/null 2>&1
[[ -f "$DROPIN" ]] || fail 'policy apply did not install the drop-in'

# Suspend and resume reach agent-policy with the recorded profiles.
"$MCP" policy suspend >/dev/null 2>&1
[[ -d "$SUSPENDED" && ! -e "$CLAUDE_FILE" && ! -e "$DROPIN" ]] || fail 'policy suspend did not move the policy aside'
[[ -f "$CODEX_FILE" ]] || fail 'policy suspend touched the Codex policy'
expect_failure 'Claude Code MCP policy SUSPENDED since 20' "$MCP" policy verify
expect_failure 'run script/mcp policy resume' "$MCP" policy verify
"$MCP" policy resume >/dev/null 2>&1
[[ ! -e "$SUSPENDED" ]] || fail 'policy resume left the suspended directory'
cmp -s "$CLAUDE_FILE" "$GOLD/managed-settings.json" || fail 'policy resume did not reinstall the render'
"$MCP" policy verify >/dev/null || fail 'policy verify failed after resume'
# Without ai-agents there is no Claude Code policy to suspend.
expect_failure 'ai-agents is not selected' env FAKE_PROFILES=core,dev "$MCP" policy suspend

[[ "$(cksum "$ROOT/mcp/catalogue.json" "$ROOT"/tests/fixtures/agent-policy/*)" == "$REAL_SUMS" ]] || fail 'the real files were modified'
echo 'mcp: OK'
