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

echo 'update-report parser tests passed.'
