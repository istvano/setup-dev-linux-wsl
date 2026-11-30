#!/usr/bin/env bash
# Helpers for script/test-install. Sourced, not run.

# _cidr_range CIDR: print "first last" of an IPv4 CIDR as integers; fail on a malformed one.
_cidr_range() {
  local cidr="$1" ip len a b c d mask first
  [[ "$cidr" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})/([0-9]{1,2})$ ]] || return 1
  a="${BASH_REMATCH[1]}" b="${BASH_REMATCH[2]}" c="${BASH_REMATCH[3]}" d="${BASH_REMATCH[4]}"
  len="${BASH_REMATCH[5]}"
  ((a <= 255 && b <= 255 && c <= 255 && d <= 255 && len <= 32)) || return 1
  ip=$(((a << 24) | (b << 16) | (c << 8) | d))
  mask=$(((0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF))
  first=$((ip & mask))
  printf '%s %s\n' "$first" $((first | (~mask & 0xFFFFFFFF)))
}

# cidr_overlaps A B: 0 when the two IPv4 CIDRs share an address, 1 when they do not,
# 2 when either is malformed.
cidr_overlaps() {
  local IFS=$' \t\n' # common.sh narrows IFS; these helpers split on spaces
  local a_first a_last b_first b_last
  read -r a_first a_last < <(_cidr_range "$1") || return 2
  read -r b_first b_last < <(_cidr_range "$2") || return 2
  ((a_first <= b_last && b_first <= a_last))
}

# routes_overlapping ROUTES CIDR: print each destination in ROUTES (`ip -4 route` text)
# that overlaps CIDR, one per line.
routes_overlapping() {
  local IFS=$' \t\n' # common.sh narrows IFS; split route lines on spaces
  local first _
  while read -r first _; do
    if [[ "$first" == */* ]] && cidr_overlaps "$first" "$2"; then
      printf '%s\n' "$first"
    fi
  done <<<"$1"
}

# substrate_subnet_choice ROUTES DEFAULT: print the CIDR to use. DEFAULT when no route
# overlaps it; else the first free /16 of 172.31, 172.29, 172.28 ... 172.16 (172.30 is
# the usual default, so it is not a candidate). When nothing is free, print nothing and
# fail.
substrate_subnet_choice() {
  local routes="$1" default="$2" candidate
  if [[ -z "$(routes_overlapping "$routes" "$default")" ]]; then
    printf '%s\n' "$default"
    return 0
  fi
  for candidate in 172.31.0.0/16 172.29.0.0/16 $(seq -f '172.%g.0.0/16' 28 -1 16); do
    if [[ -z "$(routes_overlapping "$routes" "$candidate")" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# apt_locks_held: 0 when any process holds a dpkg or apt lock. TEST_INSTALL_LOCKS_HELD_CMD
# replaces the probe in tests. Uses fuser when present (it reports holders without taking
# the lock); otherwise `flock -n` fails on a held lock. Both run through sudo: the lock
# files are root-owned.
apt_locks_held() {
  local lock files=(/var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock)
  if [[ -n "${TEST_INSTALL_LOCKS_HELD_CMD:-}" ]]; then
    bash -c "$TEST_INSTALL_LOCKS_HELD_CMD"
    return
  fi
  for lock in "${files[@]}"; do
    [[ -e "$lock" ]] || continue
    if command -v fuser >/dev/null 2>&1; then
      ! sudo -n fuser "$lock" >/dev/null 2>&1 || return 0
    else
      sudo -n flock -n "$lock" true >/dev/null 2>&1 || return 0
    fi
  done
  return 1
}

# wait_for_apt_locks: poll every TEST_INSTALL_LOCK_INTERVAL (5) seconds until no lock is
# held; fail after TEST_INSTALL_LOCK_TIMEOUT (600) seconds.
wait_for_apt_locks() {
  local timeout="${TEST_INSTALL_LOCK_TIMEOUT:-600}" interval="${TEST_INSTALL_LOCK_INTERVAL:-5}" start=$SECONDS
  while apt_locks_held; do
    if ((SECONDS - start >= timeout)); then
      printf 'apt locks still held after %ss\n' "$timeout" >&2
      return 1
    fi
    sleep "$interval"
  done
}
