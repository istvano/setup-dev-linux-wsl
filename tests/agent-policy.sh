#!/usr/bin/env bash
# script/agent-policy and mcp/catalogue.json. Behaviour runs against a fake sudo on
# PATH (it logs, then runs the command as the current user) and temporary policy
# directories, so it needs neither root nor Linux. The renders are compared byte for
# byte with the golden files in tests/fixtures/agent-policy/ and parsed with jq and
# Python's tomllib, the parsers closest to what Claude Code and Codex do.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/agent-policy"
CATALOGUE="$ROOT/mcp/catalogue.json"
FX="$ROOT/tests/fixtures/agent-policy"
[[ -x "$SCRIPT" ]] || fail "script/agent-policy is missing or not executable"
[[ -f "$CATALOGUE" ]] || fail "mcp/catalogue.json is missing"
command -v jq >/dev/null 2>&1 || fail "jq is required by tests/agent-policy.sh"
python3 -c 'import tomllib' 2>/dev/null || fail "python3 3.11+ (tomllib) is required by tests/agent-policy.sh"

# --- The catalogue: setup-dev-mac's nineteen entries, exactly and in order (its ADR-029, ADR-060).
expected='{"name":"context7","source":"user","command":["npx","-y","@upstash/context7-mcp@4.9.1"]}
{"name":"fetch","source":"user","command":["uvx","mcp-server-fetch@2026.11.27"]}
{"name":"git","source":"user","command":["uvx","mcp-server-git@2026.11.27"]}
{"name":"sequential-thinking","source":"user","command":["npx","-y","@modelcontextprotocol/server-sequential-thinking@2.2.0"]}
{"name":"atlassian","source":"user","url":"https://mcp.atlassian.com/v2/mcp"}
{"name":"slack","source":"user","command":["npx","-y","slack-mcp-server@1.3.0"]}
{"name":"context7-remote","source":"project","url":"https://mcp.context7.com/mcp"}
{"name":"context7-plugin","source":"plugin","url":"https://mcp.context7.com/mcp?client=claude-code-plugin"}
{"name":"chrome-devtools","source":"plugin","command":["npx","chrome-devtools-mcp@1.11.0"]}
{"name":"playwright","source":"user","command":["npx","-y","@playwright/mcp@0.0.86"]}
{"name":"github","source":"plugin","url":"https://api.githubcopilot.com/mcp/"}
{"name":"gmail","source":"connector","url":"https://gmailmcp.googleapis.com/mcp/v1"}
{"name":"google-calendar","source":"connector","url":"https://calendarmcp.googleapis.com/mcp/v1"}
{"name":"google-drive","source":"connector","url":"https://drivemcp.googleapis.com/mcp/v1"}
{"name":"google-docs","source":"connector","url":"https://docsmcp.googleapis.com/mcp/v1"}
{"name":"google-sheets","source":"connector","url":"https://sheetsmcp.googleapis.com/mcp/v1"}
{"name":"google-slides","source":"connector","url":"https://slidesmcp.googleapis.com/mcp/v1"}
{"name":"excalidraw","source":"connector","url":"https://mcp.excalidraw.com/mcp"}
{"name":"claude-docs","source":"connector","url":"https://api.anthropic.com/v1/pages/mcp"}'
[[ "$(jq -c '.[]' "$CATALOGUE")" == "$expected" ]] ||
  fail "mcp/catalogue.json is not the Mac's nineteen entries in order: $(jq -c '.[]' "$CATALOGUE")"
refute_match '@(latest|next|beta|canary|\*)"' "$CATALOGUE"
refute_match 'serverName' "$CATALOGUE"

# Nothing the script installs is ever deleted or forced. Its only rm is the trap that
# removes its own mktemp -d render directory; that one line is excluded, by exact text.
# shellcheck disable=SC2016  # a literal source line, not an expansion
trap_line='trap '\''rm -rf "$tmpdir"'\'' EXIT'
[[ "$(grep -c -x -F -- "$trap_line" "$SCRIPT")" -eq 1 ]] || fail "the render-directory trap line changed: update this test"
assert_match '^tmpdir="\$\(mktemp -d\)"$' "$SCRIPT"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
grep -v -x -F -- "$trap_line" "$SCRIPT" >"$tmp/script-without-trap"
refute_match '(^|[^[:alnum:]_-])rm |--force|unlink|shred' "$tmp/script-without-trap"
refute_match 'curl|wget|\| *(ba)?sh' "$SCRIPT"

# Never as root: EUID is readonly, so assert statically, as tests/docker-setup.sh does,
# that the guard sits after the --check branch (which needs no privilege) and before the
# first sudo call.
guard="$(grep -n '^require_not_root$' "$SCRIPT" | cut -d: -f1)"
# shellcheck disable=SC2016  # a literal source line, not an expansion
checkend="$(grep -n -F '  exit "$drift"' "$SCRIPT" | cut -d: -f1)"
firstsudo="$(grep -n 'sudo ' "$SCRIPT" | grep -v -e '^[0-9]*:#' -e printf -e 'log ' | head -n1 | cut -d: -f1)"
[[ -n "$guard" && -n "$checkend" && -n "$firstsudo" && "$checkend" -lt "$guard" && "$guard" -lt "$firstsudo" ]] ||
  fail "require_not_root must follow the --check branch and precede the first sudo call"
# require_not_root itself refuses root through is_root (tests/platform.sh proves that).
assert_match '^require_not_root\(\) \{' "$ROOT/script/lib/common.sh"

bin="$tmp/bin"
mkdir -p "$bin"
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
exec "$@"
FAKE
chmod +x "$bin/sudo"

LOG="$tmp/fake.log"
CLAUDE_DIR="$tmp/etc/claude-code"
CODEX_DIR="$tmp/etc/codex"
CLAUDE_FILE="$CLAUDE_DIR/managed-settings.json"
CODEX_FILE="$CODEX_DIR/requirements.toml"
fresh() {
  rm -rf "${tmp:?}/etc"
  mkdir -p "$tmp/etc"
  : >"$LOG"
}
run() {
  STATUS=0
  OUT="$(
    PATH="$bin:$PATH" FAKE_LOG="$LOG" AGENT_POLICY_CLAUDE_DIR="$CLAUDE_DIR" \
      AGENT_POLICY_CODEX_DIR="$CODEX_DIR" "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
sudo_calls() { grep -c '^sudo ' "$LOG" || true; }

# Usage errors exit 1 and change nothing.
for args in '' '--bogus' '--check' '--profiles' '--profiles --check' '--profiles nosuch'; do
  fresh
  # shellcheck disable=SC2086  # deliberate split of the argument string
  run $args
  [[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
    fail "agent-policy '$args' should exit 1 without sudo or writes, got $STATUS: $OUT"
done

# --- Catalogue validation, through a temporary catalogue. Each must fail before any
# render, so with --check the output names the problem and reports no drift.
bad_catalogue() {
  local description="$1" pattern="$2" json="$3"
  printf '%s\n' "$json" >"$tmp/bad.json"
  fresh
  STATUS=0
  OUT="$(
    PATH="$bin:$PATH" FAKE_LOG="$LOG" AGENT_POLICY_CATALOGUE="$tmp/bad.json" \
      AGENT_POLICY_CLAUDE_DIR="$CLAUDE_DIR" AGENT_POLICY_CODEX_DIR="$CODEX_DIR" \
      "$SCRIPT" --profiles core,dev,ai-agents 2>&1
  )" || STATUS=$?
  [[ "$STATUS" -eq 1 ]] || fail "catalogue with $description was accepted: $OUT"
  [[ "$OUT" =~ $pattern ]] || fail "catalogue with $description: expected /$pattern/ in: $OUT"
  [[ "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
    fail "catalogue with $description still wrote something: $(cat "$LOG")"
}
bad_catalogue '@latest' 'unpinned' \
  '[{"name": "context7", "source": "user", "command": ["npx", "-y", "@upstash/context7-mcp@latest"]}]'
bad_catalogue 'an unversioned npx -y foo' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo"]}]'
bad_catalogue 'an unversioned scoped package' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "@scope/foo"]}]'
bad_catalogue 'an unversioned uvx package' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["uvx", "foo"]}]'
bad_catalogue 'an empty version' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["uvx", "foo@"]}]'
bad_catalogue 'an empty scoped version' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "@scope/foo@"]}]'
bad_catalogue 'a resolver naming no package' 'names no package' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y"]}]'
bad_catalogue 'a duplicate name' 'duplicate' \
  '[{"name": "git", "source": "user", "command": ["uvx", "mcp-server-git@2026.8.18"]}, {"name": "git", "source": "user", "command": ["uvx", "mcp-server-fetch@2026.8.18"]}]'
bad_catalogue 'a bad name' 'name .*must match' \
  '[{"name": "Git_Server", "source": "user", "command": ["uvx", "mcp-server-git@2026.8.18"]}]'
bad_catalogue 'a serverName entry' 'keys must be' \
  '[{"serverName": "github"}]'
bad_catalogue 'a string command' 'command must be a non-empty list' \
  '[{"name": "foo", "source": "user", "command": "npx -y foo@1.0.0"}]'
bad_catalogue 'an empty command' 'command must be a non-empty list' \
  '[{"name": "foo", "source": "user", "command": []}]'
bad_catalogue 'a control character' 'printable' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@1.0.0\n"]}]'
bad_catalogue 'an object, not a list' 'must be a list' \
  '{"name": "foo", "command": ["npx", "-y", "foo@1.0.0"]}'
bad_catalogue 'invalid JSON' 'not valid JSON' \
  '[{"name": "foo",'
# A URL entry: exactly {name, url}, an exact https:// URL with no wildcard.
bad_catalogue 'a URL entry that also has a command' 'keys must be exactly' \
  '[{"name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp", "command": ["npx", "-y", "foo@1.0.0"]}]'
bad_catalogue 'an entry with neither command nor url' 'keys must be exactly' \
  '[{"name": "atlassian"}]'
bad_catalogue 'an http:// URL' 'must start with https://' \
  '[{"name": "atlassian", "source": "user", "url": "http://mcp.atlassian.com/v2/mcp"}]'
bad_catalogue 'a wildcard host' 'wildcard' \
  '[{"name": "atlassian", "source": "user", "url": "https://*.atlassian.com/*"}]'
bad_catalogue 'a wildcard path' 'wildcard' \
  '[{"name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/*"}]'
bad_catalogue 'a URL that is a number' 'url must' \
  '[{"name": "atlassian", "source": "user", "url": 443}]'
bad_catalogue 'a URL with whitespace' 'url must not contain whitespace' \
  '[{"name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp extra"}]'
bad_catalogue 'a URL with a control character' 'url must not contain whitespace' \
  '[{"name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp\u0007"}]'
bad_catalogue 'a bad name on a URL entry' 'name .*must match' \
  '[{"name": "Atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp"}]'
# source (the Mac's ADR-060): one of user, plugin, connector, project; a connector has a url.
bad_catalogue 'a missing source' 'keys must be exactly' \
  '[{"name": "foo", "command": ["npx", "-y", "foo@1.0.0"]}]'
bad_catalogue 'source cli' 'source .* must be one of' \
  '[{"name": "foo", "source": "cli", "command": ["npx", "-y", "foo@1.0.0"]}]'
bad_catalogue 'a connector with a command' 'a connector must have a url' \
  '[{"name": "foo", "source": "connector", "command": ["npx", "-y", "foo@1.0.0"]}]'
bad_catalogue 'an unknown extra key' 'keys must be exactly' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@1.0.0"], "env": {}}]'
bad_catalogue 'a name starting with a hyphen' 'name .*must match' \
  '[{"name": "-foo", "source": "user", "command": ["npx", "-y", "foo@1.0.0"]}]'
# URLs are parsed, not pattern-matched (the Mac's hardening): each of these slipped past a
# prefix-and-wildcard check once.
bad_catalogue 'a wildcard in the userinfo' 'wildcard' \
  '[{"name": "foo", "source": "user", "url": "https://localhost:1@*/mcp"}]'
bad_catalogue 'a wildcard in the port' 'wildcard' \
  '[{"name": "foo", "source": "user", "url": "https://127.0.0.1:443*/mcp"}]'
bad_catalogue 'userinfo before another host' 'userinfo' \
  '[{"name": "foo", "source": "user", "url": "http://127.0.0.1:5055@evil.example/mcp"}]'
bad_catalogue 'userinfo on https' 'userinfo' \
  '[{"name": "foo", "source": "user", "url": "https://mcp.example.com@evil.example/mcp"}]'
bad_catalogue 'a wildcard path on loopback' 'wildcard' \
  '[{"name": "foo", "source": "user", "url": "http://127.0.0.1:5055/*"}]'
bad_catalogue 'a wildcard scheme' 'scheme' \
  '[{"name": "foo", "source": "user", "url": "*://localhost/mcp"}]'
bad_catalogue 'an upper-case scheme' 'scheme' \
  '[{"name": "foo", "source": "user", "url": "HTTPS://mcp.example.com/mcp"}]'
bad_catalogue 'a non-numeric port' 'port' \
  '[{"name": "foo", "source": "user", "url": "https://mcp.example.com:44a3/mcp"}]'
bad_catalogue 'a loopback http URL (the catalogue is https only)' 'must start with https://' \
  '[{"name": "foo", "source": "user", "url": "http://127.0.0.1:5055/mcp"}]'
# Resolver flags before the package spec: only -y, --yes, -q, --quiet and a pinned
# --package/-p/--from. Anything else lets a pinned spec run unpinned code or another registry.
flag_msg='not allowed before the package spec; only -y, --yes, -q, --quiet and pinned --package/-p/--from are'
bad_catalogue 'npx --registry before the spec' "npx flag --registry is $flag_msg" \
  '[{"name": "foo", "source": "user", "command": ["npx", "--registry", "https://evil.example", "foo@1.0.0"]}]'
bad_catalogue 'uvx --with before the spec' "uvx flag --with is $flag_msg" \
  '[{"name": "foo", "source": "user", "command": ["uvx", "--with", "evil", "foo@1.0.0"]}]'
bad_catalogue 'uvx --with-requirements=file' "uvx flag --with-requirements is $flag_msg" \
  '[{"name": "foo", "source": "user", "command": ["uvx", "--with-requirements=reqs.txt", "foo@1.0.0"]}]'
bad_catalogue 'npx --package=evil unpinned' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["npx", "--package=evil", "foo@1.0.0"]}]'
bad_catalogue 'npx -p evil unpinned' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-p", "evil", "foo@1.0.0"]}]'
bad_catalogue 'uvx --from evil unpinned' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["uvx", "--from", "evil", "foo@1.0.0"]}]'
bad_catalogue 'a --package naming no value' 'names no value' \
  '[{"name": "foo", "source": "user", "command": ["npx", "--package"]}]'
bad_catalogue 'a pinned --from with an unpinned spec' 'unpinned' \
  '[{"name": "foo", "source": "user", "command": ["uvx", "--from", "evil@1.0.0", "foo"]}]'
bad_catalogue 'whitespace in the package spec' 'package .* must not contain whitespace' \
  '[{"name": "foo", "source": "user", "command": ["npx", "-y", "foo@1.0 --registry=https://evil.example"]}]'
bad_catalogue 'an empty URL' 'url must be a non-empty string' \
  '[{"name": "foo", "source": "user", "url": ""}]'
# The validator still accepts a well-formed catalogue, so the cases above fail for
# their own reason and not for a broken validator.
printf '%s\n' '[{"name": "foo", "source": "user", "command": ["npx", "-y", "@scope/foo@1.2.3", "--flag", "--registry", "https://after.spec"]}, {"name": "baz", "source": "user", "command": ["npx", "-q", "--yes", "-p", "bar@2.0.0", "baz@1.0.0"]}, {"name": "qux", "source": "plugin", "command": ["uvx", "--from=qux@3.0", "qux-cli@3.0"]}, {"name": "bar", "source": "user", "url": "https://example.invalid/mcp"}]' >"$tmp/good.json"
fresh
STATUS=0
OUT="$(PATH="$bin:$PATH" FAKE_LOG="$LOG" AGENT_POLICY_CATALOGUE="$tmp/good.json" \
  AGENT_POLICY_CLAUDE_DIR="$CLAUDE_DIR" AGENT_POLICY_CODEX_DIR="$CODEX_DIR" \
  "$SCRIPT" --profiles core,dev,ai-agents 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 ]] || fail "a pinned scoped catalogue was refused: $OUT"

# The catalogue's source is validated, never rendered: the golden files are the Mac's bytes.
[[ "$(jq 'length' "$CATALOGUE")" -eq 19 && "$(grep -c -E '"server(Command|Url)"' "$FX/managed-settings.json")" -eq 19 ]] ||
  fail "the catalogue and the Claude Code golden file must both carry 19 entries"
[[ "$(grep -c '^\[mcp_servers\..*\.identity\]$' "$FX/requirements.toml")" -eq 19 ]] ||
  fail "the Codex golden file must carry 19 tables"

# --- Rendering: both files equal the golden fixtures byte for byte and parse.
fresh
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 ]] || fail "apply of both files failed ($STATUS): $OUT"
cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" ||
  fail "managed-settings.json differs from the golden file: $(diff "$FX/managed-settings.json" "$CLAUDE_FILE" || true)"
cmp -s "$CODEX_FILE" "$FX/requirements.toml" ||
  fail "requirements.toml differs from the golden file: $(diff "$FX/requirements.toml" "$CODEX_FILE" || true)"
jq -e . "$CLAUDE_FILE" >/dev/null || fail "managed-settings.json does not parse as JSON"
python3 -c 'import tomllib,sys; tomllib.load(open(sys.argv[1],"rb"))' "$CODEX_FILE" ||
  fail "requirements.toml does not parse as TOML"
[[ "$(jq -c 'keys_unsorted' "$CLAUDE_FILE")" == '["allowManagedMcpServersOnly","allowedMcpServers","deniedMcpServers"]' ]] ||
  fail "managed-settings.json must carry exactly the Mac's three keys in order"
[[ "$(jq -c '.allowedMcpServers' "$CLAUDE_FILE")" == "$(jq -c 'map(if .url then {serverUrl: .url} else {serverCommand: .command} end)' "$CATALOGUE")" ]] ||
  fail "allowedMcpServers is not the catalogue's commands and URLs in order"
# The URL entry, in both renders: serverUrl for Claude Code, identity.url for Codex.
atlassian_url='https://mcp.atlassian.com/v2/mcp'
[[ "$(jq -r '.allowedMcpServers[4].serverUrl' "$CLAUDE_FILE")" == "$atlassian_url" ]] ||
  fail "managed-settings.json entry five is not serverUrl $atlassian_url"
python3 - "$CODEX_FILE" "$atlassian_url" <<'PY' || fail "requirements.toml: mcp_servers.atlassian is not identity.url $atlassian_url"
import sys, tomllib
with open(sys.argv[1], "rb") as handle:
    toml = tomllib.load(handle)
sys.exit(0 if toml["mcp_servers"]["atlassian"] == {"identity": {"url": sys.argv[2]}} else 1)
PY
refute_match 'wslInheritsWindowsSettings|serverName|"source"' "$CLAUDE_FILE"
refute_match '^source[[:space:]]*=|"source"' "$CODEX_FILE"
# Codex: every command server's identity is the exact executable plus an exact matcher
# for each argument, in order. A string identity.command would ignore the arguments (any
# version). A URL server's identity is its exact URL.
python3 - "$CODEX_FILE" "$CATALOGUE" <<'PY' || fail "requirements.toml does not match the catalogue exactly"
import json, sys, tomllib
with open(sys.argv[1], "rb") as handle:
    toml = tomllib.load(handle)
with open(sys.argv[2]) as handle:
    catalogue = json.load(handle)
expected = {
    entry["name"]: {"identity": {"url": entry["url"]}} if "url" in entry else {"identity": {"command": {
        "executable": entry["command"][0],
        "args": [{"match": "exact", "value": arg} for arg in entry["command"][1:]],
    }}}
    for entry in catalogue
}
sys.exit(0 if toml == {"mcp_servers": expected} and list(toml["mcp_servers"]) == list(expected) else 1)
PY
refute_match '^[[:space:]]*(identity[[:space:]]*=[[:space:]]*\{[[:space:]]*)?command[[:space:]]*=[[:space:]]*"' "$CODEX_FILE"
# The first install says what it does to existing servers (Claude and Codex lines).
[[ "$OUT" == *'Claude Code now runs only the catalogue'"'"'s MCP servers; others, plugin servers and URLs not in the catalogue included, are refused. See docs/OPERATIONS.md, "Agent policy".'* ]] ||
  fail "a Claude install must log the effect on existing servers: $OUT"
[[ "$OUT" == *'Codex now enables only MCP servers whose table name and identity (executable and args, or URL) match the catalogue'* ]] ||
  fail "a Codex install must log the table-name rule: $OUT"
# Installed through sudo install -m 0644, into directories it created.
grep -qx "sudo install -d -m 0755 $CLAUDE_DIR" "$LOG" || fail "the Claude directory was not created: $(cat "$LOG")"
grep -qx "sudo install -d -m 0755 $CODEX_DIR" "$LOG" || fail "the Codex directory was not created: $(cat "$LOG")"
grep -qE "^sudo install -m 0644 [^ ]+/managed-settings\.json $CLAUDE_FILE\$" "$LOG" || fail "managed-settings.json not installed with sudo install -m 0644: $(cat "$LOG")"
grep -qE "^sudo install -m 0644 [^ ]+/requirements\.toml $CODEX_FILE\$" "$LOG" || fail "requirements.toml not installed with sudo install -m 0644: $(cat "$LOG")"
[[ "$(stat -c %a "$CLAUDE_FILE" 2>/dev/null || stat -f %Lp "$CLAUDE_FILE")" == 644 ]] || fail "managed-settings.json is not mode 0644"
[[ -z "$(find "$tmp/etc" -name '*.backup.*')" ]] || fail "a fresh install needs no backup"

# A second apply changes nothing: no sudo call at all.
: >"$LOG"
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "a second apply should not call sudo: $(cat "$LOG")"
[[ "$OUT" != *'now runs only'* && "$OUT" != *'now enables only'* ]] || fail "a no-change run must not repeat the effect notice: $OUT"
{ cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" && cmp -s "$CODEX_FILE" "$FX/requirements.toml"; } ||
  fail "a second apply changed the files"

# --- Profile gating: ai-agents is Claude Code, dev is Codex.
fresh
run --profiles core,ai-agents
[[ "$STATUS" -eq 0 && -f "$CLAUDE_FILE" && ! -e "$CODEX_DIR" ]] || fail "core,ai-agents must write only the Claude file: $OUT"
fresh
run --profiles core,dev
[[ "$STATUS" -eq 0 && -f "$CODEX_FILE" && ! -e "$CLAUDE_DIR" ]] || fail "core,dev must write only the Codex file: $OUT"
for mode in '' --check; do
  fresh
  # shellcheck disable=SC2086
  run --profiles core $mode
  [[ "$STATUS" -eq 0 && "$OUT" == *'nothing to do'* && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
    fail "core alone ('$mode') must do nothing: $OUT"
done

# --- --check: clean 0, missing 1, edited 1; never sudo, never a write.
fresh
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
  fail "--check on a missing install must exit 1 without sudo or writes: $OUT"
[[ "$OUT" == *"drift: $CLAUDE_FILE is missing"* && "$OUT" == *"drift: $CODEX_FILE is missing"* ]] ||
  fail "--check must report both files missing: $OUT"
run --profiles core,dev,ai-agents
: >"$LOG"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* && "$(sudo_calls)" -eq 0 ]] || fail "--check on a clean install must pass: $OUT"
printf '{"allowedMcpServers": []}\n' >"$CLAUDE_FILE"
printf '# edited\n' >>"$CODEX_FILE"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 ]] || fail "--check on an edited install must exit 1 without sudo: $OUT"
[[ "$OUT" == *"drift: $CLAUDE_FILE differs"* && "$OUT" == *"drift: $CODEX_FILE differs"* ]] ||
  fail "--check must report both files as differing: $OUT"
[[ "$OUT" == *'--- '* && "$OUT" == *'+++ '* && "$OUT" == *'-  "allowManagedMcpServersOnly": true,'* ]] ||
  fail "--check on a differing file must print a unified diff of rendered vs installed: $OUT"
[[ "$(cat "$CLAUDE_FILE")" == '{"allowedMcpServers": []}' && -z "$(find "$tmp/etc" -name '*.backup.*')" ]] ||
  fail "--check must not touch an edited file"
# Gated --check: only the selected agent's file is compared.
run --profiles core,dev --check
[[ "$STATUS" -eq 1 && "$OUT" != *managed-settings* ]] || fail "core,dev --check must look only at the Codex file: $OUT"

# --- Apply over edited files: back up the old content, then install the render.
: >"$LOG"
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 ]] || fail "apply over edited files failed ($STATUS): $OUT"
bk="$(find "$CLAUDE_DIR" -name 'managed-settings.json.backup.*')"
[[ -n "$bk" && "$(cat "$bk")" == '{"allowedMcpServers": []}' ]] || fail "the edited managed-settings.json was not backed up intact"
[[ "$(basename "$bk")" =~ ^managed-settings\.json\.backup\.[0-9]{8}T[0-9]{6}Z$ ]] || fail "backup name is not <file>.backup.<UTC timestamp>: $bk"
bk="$(find "$CODEX_DIR" -name 'requirements.toml.backup.*')"
[[ -n "$bk" && "$(tail -n1 "$bk")" == '# edited' ]] || fail "the edited requirements.toml was not backed up intact"
{ cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" && cmp -s "$CODEX_FILE" "$FX/requirements.toml"; } ||
  fail "apply did not restore the rendered files"
[[ "$OUT" == *"[WARN]"*"$CLAUDE_FILE.backup."*"owned whole"* ]] ||
  fail "a backup must warn that the file is owned whole and name the backup: $OUT"
grep -qE "^sudo cp -p $CLAUDE_FILE $CLAUDE_FILE\.backup\." "$LOG" || fail "the backup must be made with sudo: $(cat "$LOG")"
# The backup comes before the install, and the existing directories are not recreated.
[[ "$(grep -n 'managed-settings' "$LOG" | head -n1)" == *'sudo cp -p'* ]] || fail "backup must precede install: $(cat "$LOG")"
refute_match 'install -d' "$LOG"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check after repair must pass: $OUT"

# --- verify and the Windows policy report.
V="$ROOT/script/verify"
# shellcheck disable=SC2016 # literal text of verify, not an expansion
assert_match 'check "agent policy" "\$ROOT/script/agent-policy" --profiles "\$profiles" --check' "$V"
assert_match 'ai-agents' "$V"
assert_match '^  windows_claude_policy_info$' "$V"
# shellcheck disable=SC2016 # literal text of verify
assert_match '^if \[\[ "\$target" == wsl && ",\$profiles," == \*,ai-agents,\* \]\]; then$' "$V"
assert_match '^python3 +# ' "$ROOT/apt/base.list"
wp="$(mktemp -d)"
printf '{"wslInheritsWindowsSettings": true}\n' >"$wp/true.json"
printf '{"wslInheritsWindowsSettings": false}\n' >"$wp/false.json"
printf '{"allowManagedMcpServersOnly": true}\n' >"$wp/absent.json"
wpi() { ( # wpi FILE: run windows_claude_policy_info against FILE
  export WINDOWS_CLAUDE_POLICY="$1"
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  windows_claude_policy_info 2>&1
); }
in_place='Windows Claude Code policy: in place; Claude Code in this distro follows it.'
not_found='Windows Claude Code policy: not found; Claude Code in this distro uses /etc/claude-code, which root here can change. Run setup-dev-win'"'"'s dotfiles stage.'
out="$(wpi "$wp/true.json")" || fail "windows_claude_policy_info must return 0 (true)"
[[ "$out" == *"$in_place"* ]] || fail "true fixture: $out"
printf '{"other": {"wslInheritsWindowsSettings": true}}\n' >"$wp/nested.json"
printf '{"wslInheritsWindowsSettings": tru' >"$wp/malformed.json"
printf '{"wslInheritsWindowsSettings": true, "wslInheritsWindowsSettings": false}\n' >"$wp/dup.json"
for f in false absent missing nested malformed dup; do
  out="$(wpi "$wp/$f.json")" || fail "windows_claude_policy_info must return 0 ($f)"
  [[ "$out" == *"$not_found"* ]] || fail "$f fixture: $out"
done
rm -rf "$wp"

# --- Item 6: python3 missing. Apply refuses; --check says it cannot check yet (no [ERROR]).
nopy="$(mktemp -d)"
for t in bash env dirname date id uname sed grep cut tr cat basename mktemp rm cmp tput; do
  p="$(command -v "$t" 2>/dev/null || true)"
  [[ -z "$p" ]] || ln -sf "$p" "$nopy/$t"
done
STATUS=0
OUT="$(PATH="$nopy" bash "$SCRIPT" --profiles core,ai-agents --check 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 1 && "$OUT" == *'cannot check yet: python3 is not installed (the apt base step installs it)'* && "$OUT" != *'[ERROR]'* ]] ||
  fail "--check without python3 must say it cannot check yet and exit 1: $STATUS $OUT"
rm -rf "$nopy"

# --- Item 7: the script header cites the learn.chatgpt.com documentation.
assert_match 'https://learn.chatgpt.com/docs/enterprise/managed-configuration' "$SCRIPT"
refute_match 'developers.openai.com' "$SCRIPT"

echo 'agent-policy: OK'
