#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"
# shellcheck source=script/lib/update-report.sh
source "$ROOT/script/lib/update-report.sh"

FX="$ROOT/tests/fixtures/update-report"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

expect() {
  local label="$1" want="$2" got="$3"
  if [[ "$got" != "$want" ]]; then
    printf 'FAIL: %s\n--- want\n%s\n--- got\n%s\n' "$label" "$want" "$got" >&2
    exit 1
  fi
}

# catalogue_pins: scoped package and trailing URL argument (Review Focus 3).
expect "catalogue_pins" "$(printf '%s\n' \
  $'npm\t@upstash/context7-mcp\t4.0.2' \
  $'pypi\tmcp-server-fetch\t2026.8.18' \
  $'pypi\tmcp-server-git\t2026.8.18' \
  $'npm\t@modelcontextprotocol/server-sequential-thinking\t2026.7.4' \
  $'npm\tmcp-remote\t0.1.38' \
  $'npm\tslack-mcp-server\t1.3.0')" "$(catalogue_pins "$FX/catalogue.json")"

# The real catalogue parses to one pin per server.
real="$(catalogue_pins "$ROOT/mcp/catalogue.json" | wc -l)"
expect "real catalogue pin count" "$(jq 'length' "$ROOT/mcp/catalogue.json")" "${real//[[:space:]]/}"

# mac_divergence (Review Focus 4).
expect "identical" "" "$(mac_divergence "$FX/catalogue.json" "$FX/mac-identical.json")"
expect "reordered file is not divergence" "" "$(mac_divergence "$FX/catalogue.json" "$FX/mac-reordered.json")"
expect "extra on the Mac" \
  'only on the Mac: ["npx","-y","extra-mcp@1.0.0"]' \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-extra.json")"
expect "missing on the Mac" \
  'only here: ["npx","-y","slack-mcp-server@1.3.0"]' \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-missing.json")"
expect "argument order differs, both directions" "$(printf '%s\n' \
  'only here: ["uvx","mcp-server-git@2026.8.18"]' \
  'only on the Mac: ["uvx","--from","x","mcp-server-git@2026.8.18"]')" \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-argdiff.json")"

# workflow_pins.
expect "workflow_pins" "$(printf '%s\n' \
  $'action\tactions/checkout\tv7.0.1' \
  $'go\tmvdan/sh\tv3.13.1' \
  $'go\trhysd/actionlint\tv1.7.12' \
  $'go\tgitleaks/gitleaks\tv8.30.1' \
  $'release\ttwpayne/chezmoi\t2.72.0' \
  $'action\tactions/setup-go\tv6.0.0')" "$(workflow_pins "$FX/workflows")"
# The real workflows yield the same toolchain.
real_pins="$(workflow_pins "$ROOT/.github/workflows")"
[[ "$real_pins" == *twpayne/chezmoi* ]] || fail 'real workflows lack the chezmoi pin'

# version_newer: 0 when B is newer than A.
newer() { if version_newer "$1" "$2"; then echo 0; else echo 1; fi; }
expect "3.13.1 -> 3.14.0" 0 "$(newer 3.13.1 3.14.0)"
expect "3.13.1 -> 3.13.1" 1 "$(newer 3.13.1 3.13.1)"
expect "v1.7.12 -> 1.7.9" 1 "$(newer v1.7.12 1.7.9)"
expect "1.7.9 -> v1.7.12" 0 "$(newer 1.7.9 v1.7.12)"
expect "2026.8.18 -> 2026.10.1" 0 "$(newer 2026.8.18 2026.10.1)"
expect "1.2 -> 1.2.1" 0 "$(newer 1.2 1.2.1)"

# A prerelease suffix is not newer than its base (controller ruling).
expect "1.2.3 -> 1.2.3-rc1" 1 "$(newer 1.2.3 1.2.3-rc1)"
expect "1.2.3-rc1 -> 1.2.3" 0 "$(newer 1.2.3-rc1 1.2.3)"
expect "1.2.3 -> 1.2.4-rc1" 0 "$(newer 1.2.3 1.2.4-rc1)"
expect "1.2.3-rc1 -> 1.2.3-rc2" 1 "$(newer 1.2.3-rc1 1.2.3-rc2)"

echo 'update-report parser tests passed.'

# --- script/update-report ----------------------------------------------------------
# Fakes on PATH stand in for curl, brew, apt, mise, chezmoi and dpkg-query; HOME is a
# temporary directory with a recorded chezmoi config. Nothing here touches the network.
REPORT="$ROOT/script/update-report"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.config/chezmoi" "$T/net"
: >"$T/home/.config/chezmoi/chezmoi.toml"

cat >"$T/bin/chezmoi" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == execute-template ]] || exit 1
case "$2" in
  *.shell*) echo zsh ;;
  *.profiles*) echo "${FAKE_PROFILES:-core,dev}" ;;
  *) exit 1 ;;
esac
FAKE
cat >"$T/bin/curl" <<'FAKE'
#!/usr/bin/env bash
# Serves $FAKE_NET/<url with every odd character turned into _>; logs its argv.
printf '%s\n' "$*" >>"$FAKE_CURL_LOG"
hdr="" out="" url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -D) hdr="$2"; shift 2 ;;
    -o) out="$2"; shift 2 ;;
    -K) [[ "$2" == - ]] && cat >>"$FAKE_CURL_LOG.stdin"; shift 2 ;;
    -w|--max-time|--connect-timeout|-H) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
if [[ "${FAKE_CURL_MODE:-}" == fail ]]; then
  echo 'curl: (6) Could not resolve host' >&2
  exit 6
fi
if [[ "${FAKE_CURL_MODE:-}" == ratelimit && "$url" == https://api.github.com/* ]]; then
  printf 'HTTP/2 403\r\nx-ratelimit-remaining: 0\r\n\r\n' >"$hdr"
  echo '{"message":"API rate limit exceeded"}' >"$out"
  printf 403
  exit 0
fi
file="$FAKE_NET/$(printf '%s' "$url" | tr -c 'A-Za-z0-9.@%-' '_')"
if [[ -f "$file" ]]; then
  printf 'HTTP/2 200\r\n\r\n' >"$hdr"
  cp "$file" "$out"
  printf 200
else
  printf 'HTTP/2 404\r\n\r\n' >"$hdr"
  : >"$out"
  printf 404
fi
FAKE
cat >"$T/bin/brew" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "bundle check")
    if [[ -n "${FAKE_BREW_MISSING:-}" ]]; then
      echo "→ Formula $FAKE_BREW_MISSING needs to be installed or updated."
      exit 1
    fi
    echo "The Brewfile's dependencies are satisfied."
    ;;
  "outdated --formula")
    if [[ -f "${FAKE_BREW_OUTDATED:-/nonexistent}" ]]; then cat "$FAKE_BREW_OUTDATED"; else echo '{"formulae":[],"casks":[]}'; fi
    ;;
  *)
    echo "fake brew: unexpected: $*" >&2
    exit 99
    ;;
esac
FAKE
cat >"$T/bin/apt" <<'FAKE'
#!/usr/bin/env bash
[[ "$1 $2" == "list --upgradable" ]] || { echo "fake apt: unexpected: $*" >&2; exit 99; }
echo 'Listing...'
cat "${FAKE_APT_UPGRADABLE:-/dev/null}"
FAKE
cat >"$T/bin/mise" <<'FAKE'
#!/usr/bin/env bash
[[ "$1 $2" == "outdated --json" ]] || { echo "fake mise: unexpected: $*" >&2; exit 99; }
[[ -z "${FAKE_MISE_FAIL:-}" ]] || { echo "$FAKE_MISE_FAIL" >&2; exit 3; }
if [[ -f "${FAKE_MISE_OUTDATED:-/nonexistent}" ]]; then cat "$FAKE_MISE_OUTDATED"; else echo '{}'; fi
FAKE
cat >"$T/bin/dpkg-query" <<'FAKE'
#!/usr/bin/env bash
pkg="${*: -1}"
if grep -Fxq -- "$pkg" "$FAKE_INSTALLED"; then printf 'install ok installed'; else exit 1; fi
FAKE
chmod +x "$T/bin/"*

# Every package of apt/base.list counts as installed unless a test says otherwise.
reset_world() {
  rm -rf "$T/net"
  mkdir -p "$T/net"
  : >"$T/curl.log"
  rm -f "$T/curl.log.stdin"
  unset FAKE_BREW_MISSING FAKE_BREW_OUTDATED FAKE_APT_UPGRADABLE FAKE_MISE_OUTDATED FAKE_MISE_FAIL \
    FAKE_CURL_MODE GITHUB_TOKEN
  export FAKE_PROFILES=core,dev
  grep -oE '^[a-z0-9.+-]+' "$ROOT/apt/base.list" >"$T/installed"
  serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.0.16"}'
  local registry package version
  while IFS=$'\t' read -r registry package version; do
    if [[ "$registry" == npm ]]; then
      serve "https://registry.npmjs.org/${package//\//%2F}" "{\"dist-tags\":{\"latest\":\"$version\"}}"
    else
      serve "https://pypi.org/pypi/$package/json" "{\"info\":{\"version\":\"$version\"}}"
    fi
  done < <(catalogue_pins "$ROOT/mcp/catalogue.json")
  jq '{allowedMcpServers: map({serverCommand: .command})}' "$ROOT/mcp/catalogue.json" >"$T/mac.json"
  serve 'https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/managed-settings.json' "$(cat "$T/mac.json")"
  local name pinned
  while IFS=$'\t' read -r _ name pinned; do
    serve "https://api.github.com/repos/$name/releases/latest" "{\"tag_name\":\"$pinned\"}"
  done < <(workflow_pins "$ROOT/.github/workflows")
}

# serve URL BODY: the fake curl answers URL with BODY.
serve() {
  printf '%s\n' "$2" >"$T/net/$(printf '%s' "$1" | tr -c 'A-Za-z0-9.@%-' '_')"
}

# run_report: merged output in $out, exit status in $rc.
run_report() {
  rc=0
  out="$(
    env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" BREW_PREFIX="$T/nobrew" \
      FAKE_NET="$T/net" FAKE_CURL_LOG="$T/curl.log" FAKE_INSTALLED="$T/installed" \
      "$REPORT" --target linux 2>&1
  )" || rc=$?
}
has() {
  [[ "$out" == *"$1"* ]] || fail "report lacks: $1
--- report
$out"
}
lacks() {
  [[ "$out" != *"$1"* ]] || fail "report must not contain: $1
--- report
$out"
}

# Static refutations (Global Constraints): read-only, no sudo.
assert_match '^#!/usr/bin/env bash' "$REPORT"
assert_match 'set -Eeuo pipefail' "$REPORT"
assert_match 'require_not_root' "$REPORT"
refute_match '(^|[^[:alnum:]_-])sudo([^[:alnum:]_-]|$)' "$REPORT"
refute_match 'apt-get (install|upgrade|remove)|apt (install|upgrade|remove)' "$REPORT"
refute_match 'brew (install|upgrade|uninstall|update)' "$REPORT"
refute_match 'mise (install|use)' "$REPORT"
refute_match 'rm -rf' "$REPORT"
[[ "$(grep -c 'curl ' "$REPORT")" -ge 1 ]] || fail 'script has no curl'
assert_match '--max-time 20' "$REPORT"

# Baseline: everything current. Five headers, in order, exit 0.
reset_world
run_report
expect "baseline exit" 0 "$rc"
headers="$(grep -E '^== ' <<<"$out")"
expect "headers" "$(printf '%s\n' '== Declared but not installed ==' '== Waiting to upgrade ==' \
  '== Pinned tools ==' '== MCP catalogue ==' '== CI toolchain ==')" "$headers"
lacks 'not checked:'
lacks '[WARN]'
has 'homebrew/brew.lock'
has 'Nothing declared is waiting to upgrade.'

# Warnings share stdout with their details: stderr discarded, nothing is lost.
reset_world
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0"}'
stdout_only="$(
  env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" BREW_PREFIX="$T/nobrew" \
    FAKE_NET="$T/net" FAKE_CURL_LOG="$T/curl.log" FAKE_INSTALLED="$T/installed" \
    "$REPORT" --target linux 2>/dev/null
)"
[[ "$stdout_only" == *'[WARN]'*'7.1.0'*'script/install-homebrew'* ]] || fail "a warning left stdout: $stdout_only"

# Review Focus 5: nothing recorded -> verify's guidance, before any curl.
reset_world
mv "$T/home/.config/chezmoi/chezmoi.toml" "$T/chezmoi.toml.away"
run_report
mv "$T/chezmoi.toml.away" "$T/home/.config/chezmoi/chezmoi.toml"
expect "no config exit" 1 "$rc"
has 'chezmoi is not initialised'
has 'run ./bootstrap apply first'
expect "no curl before the die" "" "$(cat "$T/curl.log")"

# Declared but not installed: a missing formula, a missing apt package.
reset_world
FAKE_BREW_MISSING=ripgrep
export FAKE_BREW_MISSING
sed -i.bak '/^git$/d' "$T/installed"
run_report
unset FAKE_BREW_MISSING
expect "missing exit still 0" 0 "$rc"
has 'ripgrep'
has 'missing: git'

# Waiting to upgrade: declared things only, mise rows, the freshness note.
reset_world
export FAKE_PROFILES=core,dev,runtime-docker
cat >"$T/outdated.json" <<'JSON'
{"formulae":[{"name":"mise","installed_versions":["2026.1.0"],"current_version":"2026.2.0"},
 {"name":"somethingelse","installed_versions":["1.0"],"current_version":"2.0"}],"casks":[]}
JSON
cat >"$T/upgradable" <<'APT'
curl/resolute-updates 9.9.9 amd64 [upgradable from: 9.9.0]
docker-ce/resolute 9:30.0.0 amd64 [upgradable from: 9:29.0.0]
zzundeclared/resolute-updates 9.2 amd64 [upgradable from: 9.1]
APT
echo '{"node":{"requested":"24","current":"24.1.0","latest":"24.2.0"},"uv":{"requested":"0.9","current":"0.9.1","latest":"0.9.5"}}' >"$T/mise-outdated"
export FAKE_BREW_OUTDATED="$T/outdated.json" FAKE_APT_UPGRADABLE="$T/upgradable" FAKE_MISE_OUTDATED="$T/mise-outdated"
run_report
expect "waiting exit" 0 "$rc"
waiting="$(sed -n '/== Waiting to upgrade ==/,/== Pinned tools ==/p' <<<"$out")"
[[ "$waiting" == *'mise: 2026.1.0 -> 2026.2.0'* ]] || fail "waiting lacks mise formula: $waiting"
[[ "$waiting" == *'curl: 9.9.0 -> 9.9.9'* ]] || fail "waiting lacks curl: $waiting"
[[ "$waiting" == *'docker-ce: 9:29.0.0 -> 9:30.0.0'* ]] || fail "waiting lacks vendor docker-ce: $waiting"
[[ "$waiting" == *'node: 24.1.0 -> 24.2.0'* && "$waiting" == *'uv: 0.9.1 -> 0.9.5'* ]] || fail "waiting lacks mise rows: $waiting"
[[ "$waiting" == *'5 item(s) waiting'* ]] || fail "waiting count is not 5 (1 formula, 2 apt, 2 mise): $waiting"
[[ "$waiting" == *'apt update'* ]] || fail "waiting lacks the apt freshness note: $waiting"
[[ "$waiting" != *somethingelse* ]] || fail "undeclared formula listed: $waiting"
[[ "$waiting" != *zzundeclared* ]] || fail "undeclared apt package listed: $waiting"

# Pinned tools: Homebrew newer than the lock.
reset_world
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0"}'
run_report
expect "stale brew exit" 0 "$rc"
has '[WARN]'
has 'homebrew/brew.lock'
has '7.0.16'
has '7ef183d10e7d6e5620d7124b744b1dfbf69fc108'
has '7.1.0'
has 'script/install-homebrew'
# A prerelease "latest" is ignored, not reported as an update.
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0-rc1"}'
run_report
lacks '[WARN]'

# MCP catalogue: a stale pin, an unknown registry, divergence from the Mac copy.
reset_world
serve 'https://registry.npmjs.org/@upstash%2Fcontext7-mcp' '{"dist-tags":{"latest":"5.0.0"}}'
run_report
has '[WARN]'
has '@upstash/context7-mcp'
has '5.0.0'
reset_world
jq '. + [{"name":"x","command":["cargo","x@1.0.0"]}]' "$ROOT/mcp/catalogue.json" >"$T/cat-extra.json"
MCP_CATALOGUE="$T/cat-extra.json" run_report
expect "unknown registry exit" 0 "$rc"
lacks 'not checked: x'
reset_world
jq '.allowedMcpServers += [{"serverCommand":["npx","-y","extra-mcp@1.0.0"]}]' "$T/mac.json" >"$T/mac2.json"
serve 'https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/managed-settings.json' "$(cat "$T/mac2.json")"
run_report
has '[WARN]'
has 'only on the Mac: ["npx","-y","extra-mcp@1.0.0"]'

# CI toolchain: a stale go install pin, and a stale action.
reset_world
serve 'https://api.github.com/repos/rhysd/actionlint/releases/latest' '{"tag_name":"v1.8.0"}'
serve 'https://api.github.com/repos/actions/checkout/releases/latest' '{"tag_name":"v8.0.0"}'
run_report
has 'rhysd/actionlint'
has 'v1.8.0'
has 'actions/checkout'
has 'v8.0.0'

# A 200 that is not JSON is not checked, on the registry path and the GitHub path.
reset_world
serve 'https://registry.npmjs.org/@upstash%2Fcontext7-mcp' '<html>captive portal</html>'
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' 'oops'
run_report
has 'not checked: @upstash/context7-mcp (response was not JSON)'
has 'not checked: Homebrew release (response was not JSON)'

# An empty tag in the lock file.
reset_world
printf 'tag=\ncommit=abc\n' >"$T/brew.lock"
BREW_LOCK="$T/brew.lock" run_report
expect "empty tag exit" 0 "$rc"
has 'not checked: Homebrew pin (homebrew/brew.lock has no tag)'

# Review Focus 1: offline. Every network check says so; exit 0.
reset_world
export FAKE_CURL_MODE=fail
run_report
expect "offline exit" 0 "$rc"
has 'not checked: Homebrew release'
has 'not checked: @upstash/context7-mcp'
has 'not checked: Mac MCP catalogue'
has 'not checked: rhysd/actionlint (network unreachable)'
lacks 'is current'
lacks '[WARN]'
expect "offline: one network attempt" 1 "$(wc -l <"$T/curl.log" | tr -d '[:space:]')"
expect "offline: every section" 5 "$(grep -c '^== ' <<<"$out")"

# Review Focus 2: GitHub rate limit is not "up to date", not "no release".
reset_world
export FAKE_CURL_MODE=ratelimit
run_report
expect "rate limit exit" 0 "$rc"
has 'not checked: Homebrew release (GitHub API rate limit; set GITHUB_TOKEN)'
has 'not checked: rhysd/actionlint (GitHub API rate limit; set GITHUB_TOKEN)'
lacks 'Homebrew 7.0.16 is current'
lacks 'rhysd/actionlint v1.7.12 is current'

# GITHUB_TOKEN: reaches curl on stdin, never on argv; absent when unset.
reset_world
run_report
refute_match 'Authorization' "$T/curl.log"
[[ ! -s "$T/curl.log.stdin" ]] || fail 'stdin was used with no token set'
reset_world
export GITHUB_TOKEN=sekrit-token
run_report
unset GITHUB_TOKEN
assert_match 'Authorization: Bearer sekrit-token' "$T/curl.log.stdin"
refute_match 'sekrit|Authorization' "$T/curl.log"
refute_match 'sekrit' <(printf '%s' "$out")
[[ "$(grep -c 'api.github.com' "$T/curl.log")" == "$(grep -c 'Authorization' "$T/curl.log.stdin")" ]] ||
  fail 'the token is not sent exactly to each api.github.com call'
assert_match '--max-time 20' "$T/curl.log"
assert_match '--connect-timeout 5' "$T/curl.log"
[[ "$(grep -vc -e '--max-time 20 --connect-timeout 5' "$T/curl.log")" == 0 ]] || fail 'a curl call lacks --max-time 20 --connect-timeout 5'

# mise: empty output is current; a failing mise is not checked.
reset_world
run_report
lacks 'mise runtimes'
has 'Nothing declared is waiting to upgrade.'
reset_world
FAKE_MISE_FAIL='mise: network down' run_report
expect "mise fail exit" 0 "$rc"
has 'not checked: mise runtimes (mise: network down)'

echo 'update-report script tests passed.'
