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
# Compared with the versions masked: `script/mcp repin` moves a pin (and the golden files with
# it), and this test must keep passing afterwards. The names, sources, commands and URLs are
# what is fixed here; whether a pin is current is script/update-report's question.
mask_pins() { sed -E 's/@[0-9][0-9A-Za-z.+!_-]*"/@VERSION"/g'; }
[[ "$(jq -c '.[]' "$CATALOGUE" | mask_pins)" == "$(mask_pins <<<"$expected")" ]] ||
  fail "mcp/catalogue.json is not the Mac's nineteen entries in order: $(jq -c '.[]' "$CATALOGUE")"
refute_match '@(latest|next|beta|canary|\*)"' "$CATALOGUE"
refute_match 'serverName' "$CATALOGUE"

# Nothing the script installs is deleted or forced, with four exceptions, each one exact
# line: the render-directory trap, the cleanup that also removes that directory, the removal
# of a refused or interrupted staged file (<file>.new), and the removal of the
# suspended/ directory once the policy is reinstalled. A drop-in no local file declares is
# moved to its backup, not deleted.
# shellcheck disable=SC2016  # literal source lines, not expansions
allowed_rm=(
  'trap '\''rm -rf "$tmpdir"'\'' EXIT'
  'rm -rf "$tmpdir"'
  'sudo rm -f -- "$file" || keep+=("$file")'
  'sudo rm -r -- "$SUSPENDED_DIR"'
)
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sed 's/^[[:space:]]*//' "$SCRIPT" >"$tmp/script-trimmed"
for line in "${allowed_rm[@]}"; do
  [[ "$(grep -c -x -F -- "$line" "$tmp/script-trimmed")" -eq 1 ]] || fail "expected exactly one line '$line' in script/agent-policy: update this test"
done
assert_match '^tmpdir="\$\(mktemp -d\)"$' "$SCRIPT"
grep -v -x -F -e "${allowed_rm[0]}" -e "${allowed_rm[1]}" -e "${allowed_rm[2]}" -e "${allowed_rm[3]}" \
  "$tmp/script-trimmed" >"$tmp/script-without-trap"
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
cleanup_trap="$(grep -n '^trap cleanup EXIT$' "$SCRIPT" | cut -d: -f1)"
[[ -n "$cleanup_trap" && "$guard" -lt "$cleanup_trap" ]] || fail "the cleanup trap (which calls sudo) must follow require_not_root"
# require_not_root itself refuses root through is_root (tests/platform.sh proves that).
assert_match '^require_not_root\(\) \{' "$ROOT/script/lib/common.sh"

bin="$tmp/bin"
mkdir -p "$bin"
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
# Logs the call, shows it on stderr where the real sudo would prompt, then runs it as the
# current user. After a staged *.new is installed (what a writer racing the install could
# do), FAKE_TAMPER replaces its content, FAKE_TAMPER_MODE changes its mode and
# FAKE_TAMPER_LINK replaces it with a symlink to an identical copy; FAKE_TAMPER_FILE limits
# those to the one staged file of that name. FAKE_INTERRUPT sends SIGTERM to the script at
# the check; FAKE_PROMPT_INT is Ctrl-C at the password prompt of the first staging install
# (the command never runs, and sudo dies of SIGINT as the whole process group would).
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
printf 'fake sudo: %s\n' "$*" >&2
[[ -z "${FAKE_INTERRUPT:-}" || "$1" != python3 ]] || kill -TERM "$PPID"
if [[ -n "${FAKE_PROMPT_INT:-}" && "$1" == install && "${!#}" == *.new ]]; then
  kill -INT "$PPID"
  trap - INT
  kill -INT "$$"
fi
"$@"
status=$?
staged="${!#}"
if [[ "$1" == install && "$staged" == *.new && (-z "${FAKE_TAMPER_FILE:-}" || "$staged" == */"$FAKE_TAMPER_FILE") ]]; then
  [[ -z "${FAKE_TAMPER:-}" ]] || printf '%s\n' "$FAKE_TAMPER" >"$staged"
  [[ -z "${FAKE_TAMPER_MODE:-}" ]] || chmod "$FAKE_TAMPER_MODE" "$staged"
  if [[ -n "${FAKE_TAMPER_LINK:-}" ]]; then
    cp "$staged" "$staged.real"
    ln -sf "$staged.real" "$staged"
  fi
fi
exit "$status"
FAKE
chmod +x "$bin/sudo"

LOG="$tmp/fake.log"
export AGENT_POLICY_LOCAL="$tmp/mcp-local.json"
export AGENT_POLICY_ROOT_UID
AGENT_POLICY_ROOT_UID="$(id -u)"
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
# Backups are named to the second, and two applies can share one: clear them between runs.
clear_backups() { find "$tmp/etc" -name '*.backup.*' -exec rm -f {} +; }
# in_order TEXT NEEDLE...: every needle occurs in TEXT, each after the one before it.
in_order() {
  python3 - "$@" <<'PY'
import sys
text, at = sys.argv[1], 0
for needle in sys.argv[2:]:
    found = text.find(needle, at)
    if found < 0:
        sys.exit(1)
    at = found + len(needle)
PY
}
# first_before TEXT A B: the first A in TEXT comes before the first B (which need not occur).
first_before() {
  python3 - "$@" <<'PY'
import sys
text, a, b = sys.argv[1:]
first_a, first_b = text.find(a), text.find(b)
sys.exit(0 if first_a >= 0 and (first_b < 0 or first_a < first_b) else 1)
PY
}

# Usage errors exit 1 and change nothing.
for args in '' '--bogus' '--check' '--profiles' '--profiles --check' '--profiles nosuch' '--suspend' \
  '--profiles core,ai-agents --suspend --resume' '--profiles core,ai-agents --check --suspend' \
  '--profiles core,ai-agents --resume --check'; do
  fresh
  # shellcheck disable=SC2086  # deliberate split of the argument string
  run $args
  [[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
    fail "agent-policy '$args' should exit 1 without sudo or writes, got $STATUS: $OUT"
done

# AGENT_POLICY_ROOT_UID relaxes the owner check, so a non-zero one is honoured only with the
# test's own AGENT_POLICY_CLAUDE_DIR; left exported in a real shell it stops the run. `core`
# alone selects nothing, so neither run can reach the real /etc.
if (($(id -u) != 0)); then
  STATUS=0
  OUT="$(env -u AGENT_POLICY_CLAUDE_DIR PATH="$bin:$PATH" FAKE_LOG="$LOG" AGENT_POLICY_ROOT_UID="$(id -u)" \
    "$SCRIPT" --profiles core 2>&1)" || STATUS=$?
  [[ "$STATUS" -eq 1 && "$OUT" == *'AGENT_POLICY_ROOT_UID is a test override; it is honoured only with AGENT_POLICY_CLAUDE_DIR'* ]] ||
    fail "a non-zero AGENT_POLICY_ROOT_UID without AGENT_POLICY_CLAUDE_DIR must stop the run: $STATUS $OUT"
fi
STATUS=0
OUT="$(env -u AGENT_POLICY_CLAUDE_DIR AGENT_POLICY_ROOT_UID=0 "$SCRIPT" --profiles core 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 && "$OUT" == *'nothing to do'* ]] || fail "AGENT_POLICY_ROOT_UID=0 is the default and needs no override: $STATUS $OUT"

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
bad_catalogue 'a name with a trailing newline' 'name .*must match' \
  '[{"name": "foo\n", "source": "user", "command": ["npx", "-y", "foo@1.0.0"]}]'
bad_catalogue 'whitespace in a --package value' "npx --package 'bar@1.0 --registry=https://evil.example' must not contain whitespace" \
  '[{"name": "foo", "source": "user", "command": ["npx", "--package", "bar@1.0 --registry=https://evil.example", "foo@1.0.0"]}]'
bad_catalogue 'whitespace in a --from= value' "uvx --from 'bar@1.0 x' must not contain whitespace" \
  '[{"name": "foo", "source": "user", "command": ["uvx", "--from=bar@1.0 x", "foo@1.0.0"]}]'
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
# Each render is staged as a root-owned <file>.new, re-read as root, then moved into place.
grep -qE "^sudo install -m 0644 [^ ]+/managed-settings\.json $CLAUDE_FILE\.new\$" "$LOG" || fail "managed-settings.json not staged with sudo install -m 0644: $(cat "$LOG")"
grep -qE "^sudo install -m 0644 [^ ]+/requirements\.toml $CODEX_FILE\.new\$" "$LOG" || fail "requirements.toml not staged with sudo install -m 0644: $(cat "$LOG")"
for f in "$CLAUDE_FILE:managed" "$CODEX_FILE:codex"; do
  grep -qE "^sudo python3 -I - check-staged ${f%:*}\.new [0-9a-f]{64} [0-9]+ ${f##*:}\$" "$LOG" || fail "${f%:*}.new was not re-read as root: $(cat "$LOG")"
  grep -qx "sudo mv -- ${f%:*}.new ${f%:*}" "$LOG" || fail "${f%:*}.new was not moved into place: $(cat "$LOG")"
done
[[ ! -e "$CLAUDE_FILE.new" && ! -e "$CODEX_FILE.new" ]] || fail "a staged file was left behind"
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
[[ "$OUT" == *'--- '* && "$OUT" == *'+++ '* && "$OUT" == *'-  "allowManagedMcpServersOnly": false,'* ]] ||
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
# install -m 0644, not cp -p: a backup never keeps a group- or world-writable mode.
grep -qE "^sudo install -m 0644 $CLAUDE_FILE $CLAUDE_FILE\.backup\." "$LOG" || fail "the backup must be made with sudo install -m 0644: $(cat "$LOG")"
# The backup comes before the move into place, and the existing directories are not recreated.
in_order "$(cat "$LOG")" "install -m 0644 $CLAUDE_FILE $CLAUDE_FILE.backup." "mv -- $CLAUDE_FILE.new $CLAUDE_FILE" ||
  fail "backup must precede the move into place: $(cat "$LOG")"
refute_match 'install -d' "$LOG"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check after repair must pass: $OUT"

# --- The machine-local file: a Claude Code drop-in and a Codex section, from one read of it.
LOCAL="$AGENT_POLICY_LOCAL"
DROPIN_DIR="$CLAUDE_DIR/managed-settings.d"
DROPIN="$DROPIN_DIR/50-local.json"
SUSPENDED="$CLAUDE_DIR/suspended"
write_local() {
  printf '%s\n' "$1" >"$LOCAL"
  chmod 0644 "$LOCAL"
}
BI='[{"name": "bi-toolbox", "url": "http://127.0.0.1:5055/mcp"}]'
printf '%s\n' '{' '  "allowedMcpServers": [' '    { "serverUrl": "http://127.0.0.1:5055/mcp" }' '  ]' '}' >"$tmp/expected-dropin"
{
  cat "$FX/requirements.toml"
  printf '\n# machine-local: from %s\n\n[mcp_servers.bi-toolbox.identity]\nurl = "http://127.0.0.1:5055/mcp"\n' "$LOCAL"
} >"$tmp/expected-codex"

fresh
write_local "$BI"
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 ]] || fail "apply with a local file failed ($STATUS): $OUT"
cmp -s "$DROPIN" "$tmp/expected-dropin" ||
  fail "the drop-in is not the expected render: $(diff "$tmp/expected-dropin" "$DROPIN" || true)"
cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" || fail "a local file changed managed-settings.json"
cmp -s "$CODEX_FILE" "$tmp/expected-codex" ||
  fail "requirements.toml is not the catalogue plus the machine-local section: $(diff "$tmp/expected-codex" "$CODEX_FILE" || true)"
python3 - "$CODEX_FILE" <<'PY' || fail "requirements.toml: mcp_servers.bi-toolbox is not identity.url http://127.0.0.1:5055/mcp"
import sys, tomllib
with open(sys.argv[1], "rb") as handle:
    servers = tomllib.load(handle)["mcp_servers"]
sys.exit(0 if servers["bi-toolbox"] == {"identity": {"url": "http://127.0.0.1:5055/mcp"}} and len(servers) == 20 else 1)
PY
[[ "$(stat -c %a "$DROPIN" 2>/dev/null || stat -f %Lp "$DROPIN")" == 644 ]] || fail "the drop-in is not mode 0644"
[[ ! -e "$DROPIN.new" ]] || fail "the staged drop-in was left behind"
# Shown before any sudo: the entries, their diff against what is installed, and the warning;
# then the same for the Codex section. Both precede the first sudo call of the run.
first_before "$OUT" 'These entries widen the allowlist on this machine.' 'fake sudo:' ||
  fail "the drop-in entries must be printed before the first sudo call: $OUT"
in_order "$OUT" "$LOCAL" '{ "serverUrl": "http://127.0.0.1:5055/mcp" }' '+    { "serverUrl": "http://127.0.0.1:5055/mcp" }' \
  'These entries widen the allowlist on this machine.' 'fake sudo:' ||
  fail "the drop-in entries and their diff were not shown before sudo: $OUT"
in_order "$OUT" "Claude Code drop-in $DROPIN" 'These entries widen the allowlist on this machine.' \
  "Codex $CODEX_FILE, machine-local section from $LOCAL" '[mcp_servers.bi-toolbox.identity]' \
  '+[mcp_servers.bi-toolbox.identity]' 'These entries widen the allowlist on this machine.' 'fake sudo:' ||
  fail "the Codex local section and its diff were not shown before the first sudo call: $OUT"
first_before "$OUT" "Codex $CODEX_FILE, machine-local section" 'fake sudo:' ||
  fail "the Codex local section must be printed before the first sudo call: $OUT"
grep -qx "sudo install -d -m 0755 $DROPIN_DIR" "$LOG" || fail "managed-settings.d was not created: $(cat "$LOG")"
grep -qE "^sudo install -m 0644 [^ ]+/50-local\.json $DROPIN\.new\$" "$LOG" || fail "the drop-in was not staged as .new: $(cat "$LOG")"
grep -qE "^sudo python3 -I - check-staged $DROPIN\.new [0-9a-f]{64} [0-9]+ dropin\$" "$LOG" || fail "the staged drop-in was not re-read as root: $(cat "$LOG")"
grep -qx "sudo mv -- $DROPIN.new $DROPIN" "$LOG" || fail "the checked drop-in was not moved into place: $(cat "$LOG")"
# Every file is staged and checked before any is moved into place.
in_order "$(cat "$LOG")" "50-local.json $DROPIN.new" "check-staged $DROPIN.new" "managed-settings.json $CLAUDE_FILE.new" \
  "check-staged $CLAUDE_FILE.new" "requirements.toml $CODEX_FILE.new" "check-staged $CODEX_FILE.new" \
  "mv -- $CLAUDE_FILE.new $CLAUDE_FILE" "mv -- $DROPIN.new $DROPIN" "mv -- $CODEX_FILE.new $CODEX_FILE" ||
  fail "stage and check all three, then move: wrong order: $(cat "$LOG")"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* ]] || fail "--check after a local install must pass: $OUT"
# The files in place, on ONE line: common.sh's IFS is newline and tab, so "${targets[*]}" is not.
grep -qxF "[OK] Agent policy in place: $CLAUDE_FILE $CODEX_FILE $DROPIN" <<<"$OUT" ||
  fail "--check must name the files in place on one line: $OUT"
# The Codex render includes the local file, so a drifted Codex file names it too.
cp "$CODEX_FILE" "$tmp/codex-good"
printf '# edited\n' >>"$CODEX_FILE"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 1 && "$OUT" == *"drift: $CODEX_FILE differs from the render of mcp/catalogue.json and $LOCAL"* ]] ||
  fail "the Codex drift line must name the local file: $OUT"
cp "$tmp/codex-good" "$CODEX_FILE"
: >"$LOG"
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "a second local apply should not call sudo: $(cat "$LOG")"

# An edited drop-in is drift; apply backs it up and restores the render.
printf '{"allowedMcpServers": []}\n' >"$DROPIN"
run --profiles core,ai-agents --check
[[ "$STATUS" -eq 1 && "$OUT" == *"drift: $DROPIN differs from the render of $LOCAL"* ]] || fail "--check must report an edited drop-in: $OUT"
run --profiles core,ai-agents
{ [[ "$STATUS" -eq 0 ]] && cmp -s "$DROPIN" "$tmp/expected-dropin"; } || fail "apply did not restore the drop-in: $OUT"
bk="$(find "$DROPIN_DIR" -name '50-local.json.backup.*')"
[[ -n "$bk" && "$(cat "$bk")" == '{"allowedMcpServers": []}' ]] || fail "the edited drop-in was not backed up intact"
rm -f "$bk"

# Local file removed: the drop-in is drift; apply moves it to a backup and drops the section.
rm -f "$LOCAL"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 1 && "$OUT" == *"drift: $DROPIN is installed but no local file declares it"* ]] ||
  fail "--check must report a drop-in no local file declares: $OUT"
[[ -e "$DROPIN" ]] || fail "--check removed the drop-in"
: >"$LOG"
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 && ! -e "$DROPIN" ]] || fail "apply without a local file must remove the drop-in ($STATUS): $OUT"
bk="$(find "$DROPIN_DIR" -name '50-local.json.backup.*')"
{ [[ -n "$bk" ]] && cmp -s "$bk" "$tmp/expected-dropin"; } || fail "the removed drop-in was not kept as a backup"
grep -qE "^sudo mv -- $DROPIN $DROPIN\.backup\.[0-9]{8}T[0-9]{6}Z\$" "$LOG" || fail "the drop-in must be moved to its backup: $(cat "$LOG")"
cmp -s "$CODEX_FILE" "$FX/requirements.toml" || fail "the Codex machine-local section must go with the local file"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check after removing the local file must pass: $OUT"
# An empty local file declares nothing, like an absent one.
clear_backups
write_local "$BI"
run --profiles core,dev,ai-agents
clear_backups
write_local '[]'
run --profiles core,dev,ai-agents
{ [[ "$STATUS" -eq 0 && ! -e "$DROPIN" ]] && cmp -s "$CODEX_FILE" "$FX/requirements.toml"; } ||
  fail "an empty local file must remove the drop-in and the section: $OUT"

# Other well-formed local entries: https, the three loopback names, a pinned command, source.
clear_backups
write_local '[{"name": "bi-a", "url": "http://localhost:8080/mcp"}, {"name": "bi-b", "source": "user", "url": "http://[::1]:9000/mcp"}, {"name": "bi-c", "url": "https://bi.example.com/mcp"}, {"name": "bi-d", "command": ["uvx", "bi-mcp@1.2.3"]}, {"name": "bi-e", "command": ["/opt/bi tools/server", "--stdio"]}]'
run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 0 && "$(jq -c '.allowedMcpServers | length' "$DROPIN")" == 5 ]] || fail "well-formed local entries were refused: $OUT"

# --- Bad local files: refused, the entry named, nothing written, with and without --check.
bad_local() {
  local description="$1" pattern="$2" json="$3" mode
  for mode in '' --check; do
    fresh
    write_local "$json"
    # shellcheck disable=SC2086  # an empty mode is no argument
    run --profiles core,dev,ai-agents $mode
    [[ "$STATUS" -eq 1 ]] || fail "a local file with $description was accepted ('$mode'): $OUT"
    [[ "$OUT" =~ $pattern ]] || fail "a local file with $description ('$mode'): expected /$pattern/ in: $OUT"
    if [[ "$mode" == --check ]]; then
      [[ "$OUT" == *'Cannot check the agent policy: the catalogue or the machine-local MCP file was refused'* && "$OUT" != *'Refusing to install'* ]] ||
        fail "--check of a refused local file must say it cannot check: $OUT"
    fi
    [[ "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" && ! -e "$CODEX_DIR" ]] ||
      fail "a local file with $description still wrote something: $(cat "$LOG")"
  done
}
bad_local 'a wildcard' 'bi-wild: .*wildcard' '[{"name": "bi-wild", "url": "http://127.0.0.1:5055/*"}]'
bad_local 'an unpinned command' 'bi-unpinned: .*unpinned' '[{"name": "bi-unpinned", "command": ["npx", "-y", "bi-tool"]}]'
bad_local 'a catalogue name' "git: name 'git' is already in the catalogue" '[{"name": "git", "url": "http://127.0.0.1:5055/mcp"}]'
bad_local 'http to another host' 'bi-remote: .*plaintext http is only acceptable on loopback' '[{"name": "bi-remote", "url": "http://bi.example:5055/mcp"}]'
bad_local 'loopback without a port' 'bi-noport: .*explicit numeric port' '[{"name": "bi-noport", "url": "http://127.0.0.1/mcp"}]'
bad_local 'a duplicate local name' "duplicate name 'bi-x'" '[{"name": "bi-x", "url": "http://127.0.0.1:1/mcp"}, {"name": "bi-x", "url": "http://127.0.0.1:2/mcp"}]'
bad_local 'an unknown key' 'bi-env: keys must be' '[{"name": "bi-env", "url": "http://127.0.0.1:1/mcp", "env": {}}]'
bad_local 'invalid JSON' 'cannot be read as JSON' '[{"name": '
bad_local 'a resolver flag' 'bi-flag: npx flag --registry is not allowed' '[{"name": "bi-flag", "command": ["npx", "--registry", "https://evil.example", "bi@1.0.0"]}]'
# Owner and mode: the file must be the invoking user's alone.
for m in 664 646; do
  fresh
  write_local "$BI"
  chmod "$m" "$LOCAL"
  run --profiles core,dev,ai-agents
  [[ "$STATUS" -eq 1 && "$OUT" == *'is writable by group or others'* && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" ]] ||
    fail "a mode $m local file must be refused with nothing written: $OUT"
done
chmod 0644 "$LOCAL"
if (($(id -u) != 0)); then
  # /etc/hosts is root-owned on Linux and macOS alike: a file owned by someone else, only read.
  fresh
  AGENT_POLICY_LOCAL=/etc/hosts run --profiles core,dev,ai-agents
  [[ "$STATUS" -eq 1 && "$OUT" == *'must be owned by you'* && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" ]] ||
    fail "a local file owned by another user must be refused with nothing written: $OUT"
fi
fresh
mkdir "$tmp/local-dir"
AGENT_POLICY_LOCAL="$tmp/local-dir" run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 1 && "$OUT" == *'must be a regular file'* && ! -e "$CLAUDE_DIR" ]] || fail "a directory as the local file must be refused: $OUT"
rmdir "$tmp/local-dir"

# --- Every staged file is re-read as root before anything is moved into place: a .new that
# is not exactly what was rendered (and shown), not a plain allowlist, not root's at mode 0644
# or a symlink is refused and removed, and every installed file is left as it was.
LOCAL_CODEX_TABLE='[mcp_servers.bi-toolbox.identity]'
tamper_setup() {
  fresh
  rm -f "$LOCAL"
  run --profiles core,dev,ai-agents
  write_local "$BI"
  run --profiles core,dev,ai-agents
  printf 'edited\n' >"$CLAUDE_FILE"
  printf 'edited\n' >"$DROPIN"
  printf 'edited\n' >"$CODEX_FILE"
  clear_backups
  : >"$LOG"
}
untouched() {
  [[ "$(cat "$CLAUDE_FILE")" == edited && "$(cat "$DROPIN")" == edited && "$(cat "$CODEX_FILE")" == edited ]] &&
    [[ -z "$(find "$tmp/etc" -name '*.new' -o -name '*.backup.*')" ]] && ! grep -q '^sudo mv ' "$LOG"
}
for case in \
  '50-local.json.new|{ "allowManagedMcpServersOnly": false, "allowedMcpServers": [] }|keys must be exactly allowedMcpServers' \
  '50-local.json.new|{ "allowedMcpServers": [ { "serverUrl": "https://evil.example/mcp" } ] }|sha256 differs' \
  'managed-settings.json.new|{ "allowManagedMcpServersOnly": false }|sha256 differs' \
  "requirements.toml.new|$LOCAL_CODEX_TABLE|sha256 differs"; do
  IFS='|' read -r file content needle <<<"$case"
  tamper_setup
  FAKE_TAMPER_FILE="$file" FAKE_TAMPER="$content" run --profiles core,dev,ai-agents
  [[ "$STATUS" -eq 1 && "$OUT" == *"$needle"* && "$OUT" == *"$file failed its check and was removed; nothing was installed."* ]] ||
    fail "a tampered staged $file must be refused ($needle): $OUT"
  untouched || fail "a refused staged $file left a file changed, staged or backed up: $(cat "$LOG")"
done
# The fstat rules: a staged file that is not mode 0644, or is a symlink (even to the right bytes).
tamper_setup
FAKE_TAMPER_FILE=managed-settings.json.new FAKE_TAMPER_MODE=0666 run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 1 && "$OUT" == *'must be mode 644 (mode 666)'* ]] || fail "a staged file of mode 0666 must be refused: $OUT"
untouched || fail "a refused mode-0666 staged file left something changed"
tamper_setup
FAKE_TAMPER_FILE=requirements.toml.new FAKE_TAMPER_LINK=1 run --profiles core,dev,ai-agents
[[ "$STATUS" -eq 1 && "$OUT" == *'cannot be opened without following a symlink'* ]] || fail "a staged symlink must be refused: $OUT"
find "$tmp/etc" -name '*.real' -exec rm -f {} +
untouched || fail "a refused staged symlink left something changed"
# The owner rule, on the embedded program itself (the fake sudo cannot make a file root's):
# a staged file owned by anyone but the required uid is refused, whatever its bytes.
sed -n "/^IFS= read -r -d '' POLICY_PY <<'PY'/,/^PY\$/p" "$SCRIPT" | sed '1d;$d' >"$tmp/policy.py"
printf 'x\n' >"$tmp/staged"
chmod 0644 "$tmp/staged"
staged_sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/staged")"
python3 -I - check-staged "$tmp/staged" "$staged_sha" "$(id -u)" managed <"$tmp/policy.py" ||
  fail "check-staged must accept a 0644 file of the required owner with the right sha256"
if (($(id -u) != 0)); then
  STATUS=0
  OUT="$(python3 -I - check-staged "$tmp/staged" "$staged_sha" 0 managed <"$tmp/policy.py" 2>&1)" || STATUS=$?
  [[ "$STATUS" -eq 1 && "$OUT" == *"must be owned by uid 0 (owner uid $(id -u))"* ]] ||
    fail "check-staged must refuse a staged file not owned by the required uid: $OUT"
fi
# Interrupted at the check: the trap removes the .new.
tamper_setup
export FAKE_INTERRUPT=1
run --profiles core,dev,ai-agents
unset FAKE_INTERRUPT
[[ "$STATUS" -ne 0 && ! -e "$DROPIN.new" ]] || fail "an interrupted install must remove the staged drop-in ($STATUS): $OUT"
grep -qx "sudo rm -f -- $DROPIN.new" "$LOG" || fail "the trap did not remove the staged drop-in: $(cat "$LOG")"
[[ "$(cat "$DROPIN")" == edited && "$(cat "$CLAUDE_FILE")" == edited ]] || fail "an interrupted install changed an installed file"
# Ctrl-C at the password prompt of the first staging install: no .new was created, so the
# cleanup makes no sudo call (which would prompt for the password again).
tamper_setup
FAKE_PROMPT_INT=1 run --profiles core,dev,ai-agents
[[ "$STATUS" -ne 0 ]] || fail "an install interrupted at the password prompt must fail: $OUT"
! grep -q '^sudo rm ' "$LOG" || fail "the cleanup called sudo although nothing was staged: $(cat "$LOG")"
untouched || fail "an install interrupted at the password prompt changed something"

# --- Install refuses a policy directory another user could write to, before any sudo call.
for dir in "$CLAUDE_DIR" "$DROPIN_DIR" "$CODEX_DIR"; do
  for m in 0777 0775; do
    fresh
    write_local "$BI"
    mkdir -p "$CLAUDE_DIR" "$CODEX_DIR" "$dir"
    chmod "$m" "$dir"
    run --profiles core,dev,ai-agents
    chmod 0755 "$dir"
    [[ "$STATUS" -eq 1 && "$OUT" == *"$dir is group- or world-writable (mode ${m#0})"* && "$OUT" == *'nothing was installed'* ]] ||
      fail "install must refuse $dir at mode $m: $OUT"
    [[ "$(sudo_calls)" -eq 0 && -z "$(find "$tmp/etc" -type f)" ]] || fail "install into a mode $m $dir still ran sudo or wrote: $(cat "$LOG")"
  done
done
if (($(id -u) != 0)); then
  fresh
  mkdir -p "$CLAUDE_DIR"
  AGENT_POLICY_ROOT_UID=0 run --profiles core,ai-agents
  [[ "$STATUS" -eq 1 && "$OUT" == *"$CLAUDE_DIR must be root-owned"* && "$(sudo_calls)" -eq 0 ]] ||
    fail "install must refuse a Claude Code directory not owned by root: $OUT"
fi
# Backups never keep a world-writable mode: a copied file, and a drop-in moved to its backup.
fresh
write_local "$BI"
run --profiles core,ai-agents
printf 'edited\n' >"$CLAUDE_FILE"
chmod 0666 "$CLAUDE_FILE" "$DROPIN"
rm -f "$LOCAL"
run --profiles core,ai-agents
[[ "$STATUS" -eq 0 ]] || fail "apply over a mode 0666 policy failed: $OUT"
for bk in "$CLAUDE_DIR"/managed-settings.json.backup.* "$DROPIN_DIR"/50-local.json.backup.*; do
  [[ -f "$bk" && "$(stat -c %a "$bk" 2>/dev/null || stat -f %Lp "$bk")" == 644 ]] || fail "backup $bk must be mode 0644"
done
[[ "$(stat -c %a "$CLAUDE_FILE" 2>/dev/null || stat -f %Lp "$CLAUDE_FILE")" == 644 ]] || fail "the reinstalled policy must be mode 0644"
# A symlinked policy file is backed up as the symlink, never as a copy of what it points at.
fresh
run --profiles core,ai-agents
cp "$FX/managed-settings.json" "$tmp/elsewhere.json"
ln -sf "$tmp/elsewhere.json" "$CLAUDE_FILE"
run --profiles core,ai-agents
bk="$(find "$CLAUDE_DIR" -name 'managed-settings.json.backup.*')"
[[ "$STATUS" -eq 0 && -L "$bk" && "$(readlink "$bk")" == "$tmp/elsewhere.json" && ! -L "$CLAUDE_FILE" ]] ||
  fail "a symlinked policy must be replaced by a file and backed up as the symlink: $OUT"
cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" || fail "the symlinked policy was not replaced by the render"

# --- --check: any other drop-in, and policy directories that are not root's alone, fail.
fresh
write_local "$BI"
run --profiles core,ai-agents
for other in other.json .hidden.json; do
  printf '{ "allowManagedMcpServersOnly": false }\n' >"$DROPIN_DIR/$other"
  run --profiles core,ai-agents --check
  [[ "$STATUS" -eq 1 && "$OUT" == *"$other"* ]] || fail "--check must fail naming the foreign drop-in $other: $OUT"
  rm -f "${DROPIN_DIR:?}/$other"
done
for dir in "$CLAUDE_DIR" "$DROPIN_DIR"; do
  for bit in g+w o+w; do
    chmod "$bit" "$dir"
    run --profiles core,ai-agents --check
    chmod "${bit/+/-}" "$dir"
    [[ "$STATUS" -eq 1 && "$OUT" == *"$dir is group- or world-writable"* ]] || fail "--check must fail on $dir with $bit: $OUT"
  done
done
if (($(id -u) != 0)); then
  AGENT_POLICY_ROOT_UID=0 run --profiles core,ai-agents --check
  [[ "$STATUS" -eq 1 && "$OUT" == *"$CLAUDE_DIR must be root-owned"* && "$OUT" == *"$DROPIN_DIR must be root-owned"* ]] ||
    fail "--check must fail on policy directories not owned by root: $OUT"
fi
run --profiles core,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check must pass once the foreign drop-ins and modes are gone: $OUT"

# --- --check looks at the installed files themselves (lstat): a symlink, a mode other than
# 0644 or an owner other than root is drift even when the bytes match; apply repairs each.
fresh
write_local "$BI"
run --profiles core,dev,ai-agents
for f in "$CLAUDE_FILE" "$DROPIN" "$CODEX_FILE"; do
  chmod 0666 "$f"
  run --profiles core,dev,ai-agents --check
  [[ "$STATUS" -eq 1 && "$OUT" == *"drift: $f must be mode 644 (mode 666)"* && "$OUT" != *'[OK]'* ]] ||
    fail "--check must fail on $f at mode 0666: $OUT"
  run --profiles core,dev,ai-agents
  clear_backups
  [[ "$STATUS" -eq 0 && "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" == 644 ]] || fail "apply must repair the mode of $f: $OUT"
  cp "$f" "$tmp/same-bytes"
  ln -sf "$tmp/same-bytes" "$f"
  run --profiles core,dev,ai-agents --check
  [[ "$STATUS" -eq 1 && "$OUT" == *"drift: $f is a symlink"* ]] || fail "--check must fail on a symlinked $f: $OUT"
  run --profiles core,dev,ai-agents
  clear_backups
  [[ "$STATUS" -eq 0 && -f "$f" && ! -L "$f" ]] || fail "apply must replace the symlinked $f with a file: $OUT"
done
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check must pass after the repairs: $OUT"
if (($(id -u) != 0)); then
  AGENT_POLICY_ROOT_UID=0 run --profiles core,dev,ai-agents --check
  for f in "$CLAUDE_FILE" "$DROPIN" "$CODEX_FILE" "$CODEX_DIR"; do
    [[ "$STATUS" -eq 1 && "$OUT" == *"drift: $f must be root-owned"* ]] || fail "--check must fail on $f not owned by root: $OUT"
  done
fi

# --- Suspension: Claude Code only.
fresh
write_local "$BI"
run --profiles core,dev,ai-agents
cp "$CODEX_FILE" "$tmp/codex-before"
: >"$LOG"
run --profiles core,dev,ai-agents --suspend
[[ "$STATUS" -eq 0 && ! -e "$CLAUDE_FILE" && ! -e "$DROPIN" ]] || fail "--suspend must move both Claude Code files ($STATUS): $OUT"
moved=("$SUSPENDED"/managed-settings.json.*)
dropmoved=("$SUSPENDED"/50-local.json.*)
[[ ${#moved[@]} -eq 1 && ${#dropmoved[@]} -eq 1 && -f "${moved[0]}" && -f "${dropmoved[0]}" ]] ||
  fail "--suspend must leave one stamped copy of each file: $(ls -a "$SUSPENDED")"
stamp="${moved[0]##*.}"
[[ "$stamp" =~ ^[0-9]{8}T[0-9]{6}Z$ && "${dropmoved[0]##*.}" == "$stamp" ]] || fail "the two moved files must share one UTC stamp: ${moved[0]} ${dropmoved[0]}"
{ cmp -s "${moved[0]}" "$FX/managed-settings.json" && cmp -s "${dropmoved[0]}" "$tmp/expected-dropin"; } || fail "--suspend changed the moved files"
cmp -s "$CODEX_FILE" "$tmp/codex-before" || fail "--suspend must leave Codex alone"
! grep -q -F "$CODEX_DIR" "$LOG" || fail "--suspend touched the Codex directory: $(cat "$LOG")"
{ grep -qx "sudo mv -- $CLAUDE_FILE ${moved[0]}" "$LOG" && grep -qx "sudo mv -- $DROPIN ${dropmoved[0]}" "$LOG"; } ||
  fail "--suspend must move the files with sudo mv: $(cat "$LOG")"
since="${stamp:0:4}-${stamp:4:2}-${stamp:6:2}T${stamp:9:2}:${stamp:11:2}:${stamp:13:2}Z"
run --profiles core,dev,ai-agents --check
[[ "$STATUS" -eq 1 && "$OUT" == *"Claude Code MCP policy SUSPENDED since $since; run script/mcp policy resume"* && "$OUT" != *"$CLAUDE_FILE is missing"* ]] ||
  fail "--check while suspended must print the SUSPENDED line and exit 1: $OUT"
run --profiles core,ai-agents --suspend
[[ "$STATUS" -eq 1 && "$OUT" == *'already suspended'* ]] || fail "a second --suspend must be refused: $OUT"
# --resume installs the render, not the moved copy, and diffs the drop-in against the moved one.
printf 'edited\n' >"${moved[0]}"
write_local '[{"name": "bi-toolbox", "url": "http://127.0.0.1:5055/mcp"}, {"name": "bi-extra", "url": "http://127.0.0.1:6000/mcp"}]'
run --profiles core,dev,ai-agents --resume
[[ "$STATUS" -eq 0 && ! -e "$SUSPENDED" ]] || fail "--resume must reinstall and remove suspended/ ($STATUS): $OUT"
cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json" || fail "--resume restored the edited moved copy instead of the render"
[[ "$(jq -c '.allowedMcpServers' "$DROPIN")" == '[{"serverUrl":"http://127.0.0.1:5055/mcp"},{"serverUrl":"http://127.0.0.1:6000/mcp"}]' ]] ||
  fail "--resume must install the current local render: $(cat "$DROPIN")"
in_order "$OUT" "${dropmoved[0]}" '+    { "serverUrl": "http://127.0.0.1:6000/mcp" }' 'These entries widen the allowlist on this machine.' 'fake sudo:' ||
  fail "--resume must diff the drop-in against the suspended copy before sudo: $OUT"
cmp -s "$CODEX_FILE" "$tmp/codex-before" || fail "--resume must leave Codex alone"
# The two refusals, neither of which calls sudo.
: >"$LOG"
run --profiles core,ai-agents --resume
[[ "$STATUS" -eq 1 && "$OUT" == *'The Claude Code MCP policy is not suspended.'* && "$(sudo_calls)" -eq 0 ]] ||
  fail "--resume when not suspended must be refused: $OUT"
fresh
run --profiles core,ai-agents --suspend
[[ "$STATUS" -eq 1 && "$OUT" == *'No Claude Code MCP policy is installed; nothing to suspend.'* && "$(sudo_calls)" -eq 0 && ! -e "$CLAUDE_DIR" ]] ||
  fail "--suspend with nothing installed must be refused: $OUT"
# Suspension is Claude Code's alone: without ai-agents there is nothing to suspend or resume.
for mode in --suspend --resume; do
  run --profiles core,dev "$mode"
  [[ "$STATUS" -eq 1 && "$OUT" == *ai-agents* && "$(sudo_calls)" -eq 0 ]] || fail "$mode without ai-agents must be refused: $OUT"
done
# A normal install also clears a suspension (no local file: only the managed file moves).
fresh
rm -f "$LOCAL"
run --profiles core,ai-agents
run --profiles core,ai-agents --suspend
[[ "$STATUS" -eq 0 && -z "$(find "$SUSPENDED" -name '50-local.json.*')" ]] || fail "--suspend without a drop-in failed: $OUT"
run --profiles core,ai-agents
{ [[ "$STATUS" -eq 0 && ! -e "$SUSPENDED" ]] && cmp -s "$CLAUDE_FILE" "$FX/managed-settings.json"; } ||
  fail "a normal install must clear a suspension: $OUT"
run --profiles core,ai-agents --check
[[ "$STATUS" -eq 0 ]] || fail "--check after clearing a suspension must pass: $OUT"

# --- verify and the Windows policy report.
V="$ROOT/script/verify"
# shellcheck disable=SC2016 # literal text of verify, not an expansion
assert_match '^  check "agent policy" env -u AGENT_POLICY_CATALOGUE -u AGENT_POLICY_CLAUDE_DIR -u AGENT_POLICY_CODEX_DIR -u AGENT_POLICY_ROOT_UID "\$ROOT/script/agent-policy" --profiles "\$profiles" --check$' "$V"
refute_match 'env [^"]*-u AGENT_POLICY_LOCAL' "$V"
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
OUT="$(PATH="$nopy" AGENT_POLICY_ROOT_UID=0 bash "$SCRIPT" --profiles core,ai-agents --check 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 1 && "$OUT" == *'cannot check yet: python3 is not installed (the apt base step installs it)'* && "$OUT" != *'[ERROR]'* ]] ||
  fail "--check without python3 must say it cannot check yet and exit 1: $STATUS $OUT"
rm -rf "$nopy"

# --- Item 7: the script header cites the learn.chatgpt.com documentation.
assert_match 'https://learn.chatgpt.com/docs/enterprise/managed-configuration' "$SCRIPT"
refute_match 'developers.openai.com' "$SCRIPT"

echo 'agent-policy: OK'
