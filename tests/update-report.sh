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

# catalogue_pins: scoped package, and a URL entry as a "url" row with no version.
expect "catalogue_pins" "$(printf '%s\n' \
  $'npm\t@upstash/context7-mcp\t4.9.1' \
  $'pypi\tmcp-server-fetch\t2026.11.27' \
  $'pypi\tmcp-server-git\t2026.11.27' \
  $'npm\t@modelcontextprotocol/server-sequential-thinking\t2.2.0' \
  $'url\tatlassian\t' \
  $'npm\tslack-mcp-server\t1.3.0')" "$(catalogue_pins "$FX/catalogue.json")"
# A trailing argument after the package, such as a URL, is ignored (Review Focus 3).
PT="$(mktemp -d)"
printf '%s\n' '[{"name": "foo", "command": ["npx", "-y", "foo@1.2.3", "https://example.invalid/sse"]}]' >"$PT/trailing.json"
expect "catalogue_pins trailing argument" $'npm\tfoo\t1.2.3' "$(catalogue_pins "$PT/trailing.json")"
rm -r -- "$PT"

# The real catalogue parses to one row per server.
real="$(catalogue_pins "$ROOT/mcp/catalogue.json" | wc -l)"
expect "real catalogue pin count" "$(jq 'length' "$ROOT/mcp/catalogue.json")" "${real//[[:space:]]/}"

# mac_divergence LOCAL MAC: whole entries (name, source, command or url) as exact JSON,
# order-insensitive; both sides are catalogue-shaped.
expect "identical" "" "$(mac_divergence "$FX/catalogue.json" "$FX/mac-identical.json")"
expect "reordered file is not divergence" "" "$(mac_divergence "$FX/catalogue.json" "$FX/mac-reordered.json")"
expect "extra on the Mac" \
  'only on the Mac: {"name":"extra","source":"user","command":["npx","-y","extra-mcp@1.0.0"]}' \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-extra.json")"
expect "missing on the Mac" \
  'only here: {"name":"slack","source":"user","command":["npx","-y","slack-mcp-server@1.3.0"]}' \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-missing.json")"
expect "argument order differs, both directions" "$(printf '%s\n' \
  'only here: {"name":"git","source":"user","command":["uvx","mcp-server-git@2026.11.27"]}' \
  'only on the Mac: {"name":"git","source":"user","command":["uvx","--from","x","mcp-server-git@2026.11.27"]}')" \
  "$(mac_divergence "$FX/catalogue.json" "$FX/mac-argdiff.json")"
PT="$(mktemp -d)"
# A different URL is divergence in both directions.
jq 'map(if .name == "atlassian" then .url = "https://mcp.atlassian.com/v1/sse" else . end)' \
  "$FX/mac-identical.json" >"$PT/mac-v1.json"
expect "URL entry differs, both directions" "$(printf '%s\n' \
  'only here: {"name":"atlassian","source":"user","url":"https://mcp.atlassian.com/v2/mcp"}' \
  'only on the Mac: {"name":"atlassian","source":"user","url":"https://mcp.atlassian.com/v1/sse"}')" \
  "$(mac_divergence "$FX/catalogue.json" "$PT/mac-v1.json")"
# A different source is divergence, though the command is the same.
jq 'map(if .name == "slack" then .source = "plugin" else . end)' "$FX/mac-identical.json" >"$PT/mac-source.json"
expect "source differs, both directions" "$(printf '%s\n' \
  'only here: {"name":"slack","source":"user","command":["npx","-y","slack-mcp-server@1.3.0"]}' \
  'only on the Mac: {"name":"slack","source":"plugin","command":["npx","-y","slack-mcp-server@1.3.0"]}')" \
  "$(mac_divergence "$FX/catalogue.json" "$PT/mac-source.json")"
# The real catalogue against itself, and with playwright one release behind on the Mac:
# one line each way, and the key order inside an entry does not matter.
expect "real catalogue against itself" "" "$(mac_divergence "$ROOT/mcp/catalogue.json" "$ROOT/mcp/catalogue.json")"
# The pin is whatever the catalogue carries now (`script/mcp repin` moves it); the new one is
# a version no catalogue pins.
live_pin="$(jq -r '.[] | select(.name == "playwright") | .command[2]' "$ROOT/mcp/catalogue.json")"
jq 'map(if .name == "playwright" then .command[2] = "@playwright/mcp@9.9.9" else . end)' \
  "$ROOT/mcp/catalogue.json" >"$PT/mac-playwright.json"
expect "playwright pinned differently on the Mac" "$(printf '%s\n' \
  "only here: {\"name\":\"playwright\",\"source\":\"user\",\"command\":[\"npx\",\"-y\",\"$live_pin\"]}" \
  'only on the Mac: {"name":"playwright","source":"user","command":["npx","-y","@playwright/mcp@9.9.9"]}')" \
  "$(mac_divergence "$ROOT/mcp/catalogue.json" "$PT/mac-playwright.json")"
jq -c 'map({command, url, source, name} | with_entries(select(.value != null)))' "$ROOT/mcp/catalogue.json" >"$PT/mac-keyorder.json"
expect "key order inside an entry is not divergence" "" "$(mac_divergence "$ROOT/mcp/catalogue.json" "$PT/mac-keyorder.json")"
rm -r -- "$PT"

# workflow_pins.
expect "workflow_pins" "$(printf '%s\n' \
  $'action\tactions/checkout\tv7.0.1' \
  $'go\tmvdan/sh\tv3.14.1' \
  $'go\trhysd/actionlint\tv1.7.12' \
  $'go\tgitleaks/gitleaks\tv8.30.1' \
  $'release\ttwpayne/chezmoi\t2.74.2' \
  $'action\tactions/setup-go\tv6.0.0')" "$(workflow_pins "$FX/workflows")"
# The real workflows yield the same five tools (versions move with every bump, so only
# their shape is asserted).
real_pins="$(workflow_pins "$ROOT/.github/workflows")"
expect "real workflow pins" "$(printf '%s\n' \
  $'action\tactions/checkout' \
  $'go\tmvdan/sh' \
  $'go\trhysd/actionlint' \
  $'go\tgitleaks/gitleaks' \
  $'release\ttwpayne/chezmoi')" "$(cut -f 1,2 <<<"$real_pins")"
while IFS=$'\t' read -r _ name version; do
  [[ "$version" =~ ^v?[0-9]+\.[0-9]+ ]] || fail "real workflow pin $name has no version: '$version'"
done <<<"$real_pins"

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

# pin_retired: a pin the registry has withdrawn, whatever its number says.
expect "npm deprecated pin" \
  'deprecated on npm: Date-based versions are no longer published. This package has resumed semantic versioning at 1.0.0: install the latest version.' \
  "$(pin_retired npm 2026.7.4 "$FX/npm-deprecated.json")"
expect "npm current pin" "" "$(pin_retired npm 2.2.0 "$FX/npm-deprecated.json")"
expect "npm empty deprecation is not one" "" "$(pin_retired npm 2.1.0 "$FX/npm-deprecated.json")"
expect "npm unknown pin" "" "$(pin_retired npm 9.9.9 "$FX/npm-deprecated.json")"
expect "npm metadata without versions" "" "$(pin_retired npm 1.0.0 <(echo '{"dist-tags":{"latest":"1.0.0"}}'))"
expect "pypi yanked with a reason" 'yanked on PyPI: Fetches any URL without the robots check' \
  "$(pin_retired pypi 2026.8.18 "$FX/pypi-yanked.json")"
expect "pypi yanked without a reason" 'yanked on PyPI' "$(pin_retired pypi 2026.1.1 "$FX/pypi-yanked.json")"
expect "pypi current pin" "" "$(pin_retired pypi 2026.11.27 "$FX/pypi-yanked.json")"
expect "pypi metadata without releases" "" "$(pin_retired pypi 1.0.0 <(echo '{"info":{"version":"1.0.0"}}'))"
# The scheme change that motivated it: 2.2.0 compares lower than 2026.7.4, so
# version_newer alone would call the deprecated pin current.
expect "2026.7.4 -> 2.2.0 is not newer numerically" 1 "$(newer 2026.7.4 2.2.0)"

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
# Real mise: rows on stdout, "All tools are up to date" on stderr when there are none.
[[ "$1 $2" == "outdated --no-header" ]] || { echo "fake mise: unexpected: $*" >&2; exit 99; }
pwd >"$FAKE_MISE_PWD"
if [[ -n "${FAKE_MISE_FAIL+set}" ]]; then
  [[ -z "$FAKE_MISE_FAIL" ]] || echo "$FAKE_MISE_FAIL" >&2
  exit 3
fi
if [[ -f "${FAKE_MISE_OUTDATED:-/nonexistent}" ]]; then
  cat "$FAKE_MISE_OUTDATED"
else
  echo 'All tools are up to date' >&2
fi
FAKE
cat >"$T/bin/dpkg-query" <<'FAKE'
#!/usr/bin/env bash
pkg="${*: -1}"
if grep -Fxq -- "$pkg" "$FAKE_INSTALLED"; then printf 'install ok installed'; else exit 1; fi
FAKE
chmod +x "$T/bin/"*
# apt's package lists exist unless a test says otherwise.
mkdir -p "$T/aptlists" "$T/aptlists-empty"
: >"$T/aptlists/archive.ubuntu.com_ubuntu_dists_resolute_main_binary-amd64_Packages.lz4"

# Every package of apt/base.list counts as installed unless a test says otherwise.
reset_world() {
  rm -rf "$T/net"
  mkdir -p "$T/net"
  : >"$T/curl.log"
  rm -f "$T/curl.log.stdin"
  unset FAKE_BREW_MISSING FAKE_BREW_OUTDATED FAKE_APT_UPGRADABLE FAKE_MISE_OUTDATED FAKE_MISE_FAIL \
    FAKE_CURL_MODE GITHUB_TOKEN
  export FAKE_PROFILES=core,dev
  export APT_LISTS_DIR="$T/aptlists"
  rm -f "$T/mise.pwd"
  grep -oE '^[a-z0-9.+-]+' "$ROOT/apt/base.list" >"$T/installed"
  serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.0.18"}'
  local registry package version
  while IFS=$'\t' read -r registry package version; do
    if [[ "$registry" == npm ]]; then
      serve "https://registry.npmjs.org/${package//\//%2F}" "{\"dist-tags\":{\"latest\":\"$version\"}}"
    elif [[ "$registry" == pypi ]]; then
      serve "https://pypi.org/pypi/$package/json" "{\"info\":{\"version\":\"$version\"}}"
    fi
  done < <(catalogue_pins "$ROOT/mcp/catalogue.json")
  cp "$ROOT/mcp/catalogue.json" "$T/mac.json"
  serve 'https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/catalogue.json' "$(cat "$T/mac.json")"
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
    env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="${RUN_PATH:-$T/bin:$PATH}" BREW_PREFIX="$T/nobrew" \
      FAKE_NET="$T/net" FAKE_CURL_LOG="$T/curl.log" FAKE_INSTALLED="$T/installed" FAKE_MISE_PWD="$T/mise.pwd" \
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
# mise from $HOME (no project mise.toml), bounded, plain rows (the JSON collapses java).
assert_match 'cd "[$]HOME" && timeout 120 mise outdated --no-header' "$REPORT"
refute_match 'mise outdated --json' "$REPORT"

# Baseline: everything current. Five headers, in order, exit 0.
reset_world
run_report
expect "baseline exit" 0 "$rc"
headers="$(grep -E '^== ' <<<"$out")"
expect "headers" "$(printf '%s\n' '== Declared but not installed ==' '== Waiting to upgrade ==' \
  '== Pinned tools ==' '== MCP catalogue ==' '== CI toolchain ==')" "$headers"
# The lines no update can clear: a remote URL has no version to check, one line per URL entry.
expect "baseline: only the URL entries are not checked" \
  "$(jq -r '.[] | select(has("url")) | "not checked: " + .name + " (remote URL, no version pin)"' "$ROOT/mcp/catalogue.json")" \
  "$(grep 'not checked:' <<<"$out")"
lacks '[WARN]'
has 'homebrew/brew.lock'
has 'Homebrew (homebrew/brew.lock) 7.0.18 is current.'
has 'rhysd/actionlint v1.7.12 is current.'
has '[OK] Nothing declared is waiting to upgrade.'

# Warnings share stdout with their details: stderr discarded, nothing is lost.
reset_world
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0"}'
stdout_only="$(
  env HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" BREW_PREFIX="$T/nobrew" \
    FAKE_NET="$T/net" FAKE_CURL_LOG="$T/curl.log" FAKE_INSTALLED="$T/installed" \
    "$REPORT" --target linux 2>/dev/null
)"
[[ "$stdout_only" == *'[WARN]'*'7.1.0'*'git ls-remote'* ]] || fail "a warning left stdout: $stdout_only"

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
cat >"$T/mise-outdated" <<'MISE'
node    24    24.1.0    24.2.0    ~/.config/mise/config.toml
uv      0.9   0.9.1     0.9.5     ~/.config/mise/config.toml
rust    stable  stable  stable    ~/.config/mise/config.toml
MISE
export FAKE_BREW_OUTDATED="$T/outdated.json" FAKE_APT_UPGRADABLE="$T/upgradable" FAKE_MISE_OUTDATED="$T/mise-outdated"
run_report
expect "waiting exit" 0 "$rc"
waiting="$(sed -n '/== Waiting to upgrade ==/,/== Pinned tools ==/p' <<<"$out")"
[[ "$waiting" == *'mise: 2026.1.0 -> 2026.2.0'* ]] || fail "waiting lacks mise formula: $waiting"
[[ "$waiting" == *'curl: 9.9.0 -> 9.9.9'* ]] || fail "waiting lacks curl: $waiting"
[[ "$waiting" == *'docker-ce: 9:29.0.0 -> 9:30.0.0'* ]] || fail "waiting lacks vendor docker-ce: $waiting"
[[ "$waiting" == *'node: 24.1.0 -> 24.2.0'* && "$waiting" == *'uv: 0.9.1 -> 0.9.5'* ]] || fail "waiting lacks mise rows: $waiting"
[[ "$waiting" == *'5 item(s) waiting'* ]] || fail "waiting count is not 5 (1 formula, 2 apt, 2 mise; rust's no-op row is not one): $waiting"
[[ "$waiting" != *rust* ]] || fail "mise's no-op row (current equals latest) listed: $waiting"
[[ "$waiting" == *'apt update'* ]] || fail "waiting lacks the apt freshness note: $waiting"
[[ "$waiting" != *somethingelse* ]] || fail "undeclared formula listed: $waiting"
[[ "$waiting" != *zzundeclared* ]] || fail "undeclared apt package listed: $waiting"

# mise: one row per requested version. java's three lines stay three (the JSON form
# keyed them by tool name and kept one).
reset_world
cat >"$T/mise-outdated" <<'MISE'
java    temurin-25  temurin-25.0.4+101.0.LTS   temurin-25.0.5.1+2.0.LTS  ~/.config/mise/config.toml
java    temurin-21  temurin-21.0.12+101.0.LTS  temurin-21.0.13.1+2.0.LTS ~/.config/mise/config.toml
java    temurin-17  temurin-17.0.20+101        temurin-17.0.21.1+2       ~/.config/mise/config.toml
MISE
export FAKE_MISE_OUTDATED="$T/mise-outdated"
run_report
waiting="$(sed -n '/== Waiting to upgrade ==/,/== Pinned tools ==/p' <<<"$out")"
[[ "$waiting" == *'java: temurin-25.0.4+101.0.LTS -> temurin-25.0.5.1+2.0.LTS'* ]] || fail "waiting lacks java 25: $waiting"
[[ "$waiting" == *'java: temurin-21.0.12+101.0.LTS -> temurin-21.0.13.1+2.0.LTS'* ]] || fail "waiting lacks java 21: $waiting"
[[ "$waiting" == *'java: temurin-17.0.20+101 -> temurin-17.0.21.1+2'* ]] || fail "waiting lacks java 17: $waiting"
[[ "$waiting" == *'3 item(s) waiting'* ]] || fail "waiting count is not 3: $waiting"
expect "mise runs from HOME" "$(cd "$T/home" && pwd -P)" "$(cd "$(cat "$T/mise.pwd")" && pwd -P)"

# Real mise lists `rust stable stable stable` as outdated: current equals latest, so
# nothing would change. Alone, it leaves the all-clear reachable.
reset_world
printf 'rust    stable  stable  stable    ~/.config/mise/config.toml\n' >"$T/mise-outdated"
export FAKE_MISE_OUTDATED="$T/mise-outdated"
run_report
lacks 'rust'
lacks 'item(s) waiting'
has '[OK] Nothing declared is waiting to upgrade.'

# A source that did not answer is never summarised as "nothing waiting".
reset_world
mkdir -p "$T/bin-nobrew"
for f in "$T/bin/"*; do
  [[ "${f##*/}" == brew ]] || ln -sf "$f" "$T/bin-nobrew/"
done
# jq, and a Bash 4+ (macOS's /bin/bash is 3.2), may live beside brew.
ln -sf "$(command -v jq)" "$T/bin-nobrew/jq"
ln -sf "$(command -v bash)" "$T/bin-nobrew/bash"
nobrew_path="$T/bin-nobrew"
IFS=: read -r -a path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
  [[ -x "$d/brew" ]] || nobrew_path+=":$d"
done
RUN_PATH="$nobrew_path" run_report
expect "brew absent exit" 0 "$rc"
has 'not checked: Homebrew outdated formulae (brew is not on PATH)'
lacks 'Nothing declared is waiting to upgrade.'
has 'Nothing waiting among the sources checked; 1 not checked (above).'
# Empty apt lists: apt knows no candidates, which is not "current".
reset_world
APT_LISTS_DIR="$T/aptlists-empty" run_report
has 'not checked: apt upgradable packages (no package lists in'
lacks 'Nothing declared is waiting to upgrade.'
has 'Nothing waiting among the sources checked; 1 not checked (above).'

# Pinned tools: Homebrew newer than the lock.
reset_world
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0"}'
run_report
expect "stale brew exit" 0 "$rc"
has '[WARN]'
has 'homebrew/brew.lock'
has '7.0.18'
has '17fbd1a26be5a232c38ce78383adb3dd67c6eb13'
has '7.1.0'
has 'Bump tag AND commit together'
has 'git ls-remote https://github.com/Homebrew/brew refs/tags/<tag>'
has 'script/test-install'
has "already current through Homebrew's own update"
lacks 'install-homebrew'
# A prerelease "latest" is ignored, not reported as an update.
serve 'https://api.github.com/repos/Homebrew/brew/releases/latest' '{"tag_name":"7.1.0-rc1"}'
run_report
lacks '[WARN]'

# MCP catalogue: a URL entry is reported once as not checked, and no request is made
# for it: neither a registry lookup nor the endpoint itself.
reset_world
run_report
has 'not checked: atlassian (remote URL, no version pin)'
has "MCP catalogue matches setup-dev-mac's mcp/catalogue.json."
refute_match 'mcp-remote' "$T/curl.log"
refute_match 'mcp\.atlassian\.com' "$T/curl.log"
# The log is not empty, so the refutations above saw real requests.
assert_match 'registry\.npmjs\.org' "$T/curl.log"

# MCP catalogue: a stale pin, an unknown registry, divergence from the Mac copy.
reset_world
serve 'https://registry.npmjs.org/@upstash%2Fcontext7-mcp' '{"dist-tags":{"latest":"5.0.0"}}'
run_report
has '[WARN]'
has '@upstash/context7-mcp'
has '5.0.0'
reset_world
jq '. + [{"name":"x","source":"user","command":["cargo","x@1.0.0"]}]' "$ROOT/mcp/catalogue.json" >"$T/cat-extra.json"
MCP_CATALOGUE="$T/cat-extra.json" run_report
expect "unknown registry exit" 0 "$rc"
has 'not checked: x (no registry for cargo)'
reset_world
jq '. + [{"name":"extra","source":"user","command":["npx","-y","extra-mcp@1.0.0"]}]' "$T/mac.json" >"$T/mac2.json"
serve 'https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/catalogue.json' "$(cat "$T/mac2.json")"
run_report
has '[WARN]'
has 'only on the Mac: {"name":"extra","source":"user","command":["npx","-y","extra-mcp@1.0.0"]}'

# A pin the registry withdrew is stale even when its number compares higher than the
# latest: sequential-thinking moved from date versions (2026.7.4, all deprecated on npm)
# back to semver (2.2.0). A yanked PyPI pin is reported the same way.
reset_world
jq 'map(if .name == "sequential-thinking" then .command[2] = "@modelcontextprotocol/server-sequential-thinking@2026.7.4"
        elif .name == "fetch" then .command[1] = "mcp-server-fetch@2026.8.18" else . end)' \
  "$ROOT/mcp/catalogue.json" >"$T/cat-retired.json"
serve 'https://registry.npmjs.org/@modelcontextprotocol%2Fserver-sequential-thinking' "$(cat "$FX/npm-deprecated.json")"
serve 'https://pypi.org/pypi/mcp-server-fetch/json' "$(cat "$FX/pypi-yanked.json")"
MCP_CATALOGUE="$T/cat-retired.json" run_report
expect "retired pins exit" 0 "$rc"
has '[WARN] @modelcontextprotocol/server-sequential-thinking 2026.7.4 is deprecated on npm: Date-based versions are no longer published. This package has resumed semantic versioning at 1.0.0: install the latest version.; latest is 2.2.0.'
has 'Bump @modelcontextprotocol/server-sequential-thinking in mcp/catalogue.json'
lacks 'server-sequential-thinking 2026.7.4 is current.'
has '[WARN] mcp-server-fetch 2026.8.18 is yanked on PyPI: Fetches any URL without the robots check; latest is 2026.11.27.'
has 'Bump mcp-server-fetch in mcp/catalogue.json'
lacks 'mcp-server-fetch 2026.8.18 is pinned'
# The current pins in the same metadata are not withdrawn.
reset_world
serve 'https://registry.npmjs.org/@modelcontextprotocol%2Fserver-sequential-thinking' "$(cat "$FX/npm-deprecated.json")"
serve 'https://pypi.org/pypi/mcp-server-fetch/json' "$(cat "$FX/pypi-yanked.json")"
# The live pins are whatever repin last set, and the fixtures above name the latest release as
# 2.2.0 and 2026.11.27, so those two are set to the fixtures' latest here (and on the Mac copy).
jq 'map(if .name == "sequential-thinking" then .command[2] = "@modelcontextprotocol/server-sequential-thinking@2.2.0"
        elif .name == "fetch" then .command[1] = "mcp-server-fetch@2026.11.27" else . end)' \
  "$ROOT/mcp/catalogue.json" >"$T/cat-fixedpins.json"
serve 'https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/catalogue.json' "$(cat "$T/cat-fixedpins.json")"
MCP_CATALOGUE="$T/cat-fixedpins.json" run_report
has '@modelcontextprotocol/server-sequential-thinking 2.2.0 is current.'
has 'mcp-server-fetch 2026.11.27 is current.'
lacks '[WARN]'

# A catalogue that does not parse: not checked, and the script carries on.
reset_world
printf 'not json\n' >"$T/cat-broken.json"
MCP_CATALOGUE="$T/cat-broken.json" run_report
expect "broken catalogue exit" 0 "$rc"
has 'not checked: MCP catalogue pins (none parsed)'
has 'not checked: Mac MCP catalogue (the comparison failed'
has '== CI toolchain =='
has 'rhysd/actionlint v1.7.12 is current.'

# CI toolchain: a stale go install pin, and a stale action.
reset_world
serve 'https://api.github.com/repos/rhysd/actionlint/releases/latest' '{"tag_name":"v1.8.0"}'
serve 'https://api.github.com/repos/actions/checkout/releases/latest' '{"tag_name":"v8.0.0"}'
run_report
has 'rhysd/actionlint'
has 'v1.8.0'
has 'actions/checkout'
has 'v8.0.0'
# The chezmoi pin is a version and a checksum; both move together.
reset_world
serve 'https://api.github.com/repos/twpayne/chezmoi/releases/latest' '{"tag_name":"9.0.0"}'
run_report
has 'Bump CHEZMOI_VERSION AND CHEZMOI_SHA256 together'
# No workflow pins parsed: not checked, never an empty section.
reset_world
mkdir -p "$T/no-workflows"
WORKFLOW_DIR="$T/no-workflows" run_report
expect "no workflows exit" 0 "$rc"
has 'not checked: CI toolchain pins (none parsed)'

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
has 'not checked: Homebrew release (Could not resolve host)'
lacks '((6)'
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
lacks 'Homebrew (homebrew/brew.lock) 7.0.18 is current.'
lacks 'rhysd/actionlint v1.7.12 is current.'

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

# mise: empty stdout is current (its "All tools are up to date" is on stderr); a failing
# mise is not checked, with its first stderr line or its exit status.
reset_world
run_report
lacks 'mise runtimes'
lacks 'All tools are up to date'
has '[OK] Nothing declared is waiting to upgrade.'
reset_world
FAKE_MISE_FAIL='mise: network down' run_report
expect "mise fail exit" 0 "$rc"
has 'not checked: mise runtimes (mise: network down)'
lacks 'Nothing declared is waiting to upgrade.'
reset_world
FAKE_MISE_FAIL='' run_report
has 'not checked: mise runtimes (mise outdated exited 3)'

echo 'update-report script tests passed.'
