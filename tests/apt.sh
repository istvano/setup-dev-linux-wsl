#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

[[ -f "$ROOT/apt/base.list" ]] || fail "Missing apt/base.list"

# Every non-comment, non-blank line is "package  # purpose".
while IFS= read -r line; do
  [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
  [[ "$line" =~ ^[a-z0-9][a-z0-9+.-]+[[:space:]]+#\ .+$ ]] || fail "Malformed apt/base.list line: $line"
done <"$ROOT/apt/base.list"

# Containers own docker; the NVIDIA driver belongs to the Windows host or the distro.
# The vendor catalogue may carry nvidia-container-toolkit (gpu-nvidia, ADR-003) but never a driver.
refute_match '^(docker\.io|podman-docker|cuda-drivers|nvidia-[a-z0-9-]+)[[:space:]]' "$ROOT/apt/base.list"
# gpu-cuda (ADR-020) adds the toolkit, never `cuda` (which depends on a driver) or a driver.
refute_match '(^|[[:space:],])(cuda|cuda-drivers[a-z0-9-]*|nvidia-open[a-z0-9-]*|nvidia-driver[a-z0-9-]*)(,|[[:space:]]|$)' "$ROOT/apt/vendor.list"
# The packages apt/preferences/nvidia-cuda.pref blocks never appear in the catalogue, so
# catalogue and pin cannot drift. libnvidia-container* is the toolkit's own and may appear.
refute_match '(^|[[:space:],])(nvidia-utils-|nvidia-headless-|nvidia-kernel-|libnvidia-([^c]|c[^o]))' "$ROOT/apt/vendor.list"
assert_match '^Package: .*nvidia-container-toolkit\*' "$ROOT/apt/preferences/nvidia-cuda.pref"
assert_match '^nvidia-cuda +gpu-cuda +both .* cuda-toolkit$' "$ROOT/apt/vendor.list"

[[ -x "$ROOT/script/apt-base" ]] || fail "script/apt-base is missing or not executable"

# Every apt-get call waits for a lock another apt holds (apt-daily, unattended-upgrades)
# rather than failing at once: DPkg::Lock::Timeout, in both apt scripts.
for script in "$ROOT/script/apt-base" "$ROOT/script/apt-vendor"; do
  calls="$(grep -E '^[^#]*apt-get ' "$script")" || fail "no apt-get call found in $script"
  while IFS= read -r line; do
    [[ "$line" == *'apt-get -o DPkg::Lock::Timeout=600 '* ]] || fail "apt-get without -o DPkg::Lock::Timeout=600 in $script: $line"
  done <<<"$calls"
done

# Usage errors exit 1, like every other script (2 is not a usage convention here).
for args in --bogus '--check extra'; do
  status=0
  # shellcheck disable=SC2086  # deliberate split: "--check extra" is two arguments
  "$ROOT/script/apt-base" $args >/dev/null 2>&1 || status=$?
  [[ "$status" -eq 1 ]] || fail "apt-base $args should exit 1 (usage error), got $status"
done

# Behaviour: needs dpkg-query (Debian/Ubuntu only).
if ! command -v dpkg-query >/dev/null 2>&1; then
  if [[ "${REQUIRE_LINTERS:-0}" == 1 ]]; then
    fail "dpkg-query is missing and REQUIRE_LINTERS=1: cannot test apt-base --check"
  fi
  echo 'SKIP: dpkg-query not found; apt-base --check behaviour not tested (run on Debian/Ubuntu)'
  echo 'apt tests passed.'
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

printf 'bash  # present everywhere\n' >"$tmp/present.list"
printf 'definitely-not-a-package-xyz  # absent\n' >"$tmp/absent.list"

APT_BASE_LIST="$tmp/present.list" "$ROOT/script/apt-base" --check >/dev/null ||
  fail "apt-base --check should succeed when every package is installed"

status=0
out="$(APT_BASE_LIST="$tmp/absent.list" "$ROOT/script/apt-base" --check 2>&1)" || status=$?
[[ "$status" -eq 1 ]] || fail "apt-base --check should exit 1 for a missing package (got $status)"
[[ "$out" == *definitely-not-a-package-xyz* ]] || fail "apt-base --check should name the missing package"

echo 'apt tests passed.'
