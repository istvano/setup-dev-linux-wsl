#!/usr/bin/env bash
# Helpers for script/test-install. Sourced, not run.

# shellcheck source=script/lib/routes.sh
source "$(dirname "${BASH_SOURCE[0]}")/routes.sh"

# routes_overlapping ROUTES CIDR: print each route destination in ROUTES (`ip -4 route`
# text) that overlaps CIDR, one per line. Parsing is shared with docker-substrate.
routes_overlapping() {
  local dest
  while IFS= read -r dest; do
    if cidr_overlap "$dest" "$2"; then
      printf '%s\n' "$dest"
    fi
  done < <(route_cidrs "$1")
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

# apt_locks_held: 0 when something holds a dpkg or apt lock. dpkg and apt take fcntl
# locks, which flock(1) cannot see, so the probe is `fuser` (it names the holders of a file)
# and, where fuser is absent, a check for the processes that take those locks.
# TEST_INSTALL_LOCKS_HELD_CMD replaces the probe in tests. Needs working passwordless sudo
# (the lock files are root-owned); the caller checks that first, so an error here is never
# read as "free".
apt_locks_held() {
  local lock files=(/var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock)
  # TEST_INSTALL_LOCK_FILES (space-separated paths) replaces the list in tests.
  [[ -z "${TEST_INSTALL_LOCK_FILES:-}" ]] || IFS=' ' read -r -a files <<<"$TEST_INSTALL_LOCK_FILES"
  if [[ -n "${TEST_INSTALL_LOCKS_HELD_CMD:-}" ]]; then
    bash -c "$TEST_INSTALL_LOCKS_HELD_CMD"
    return
  fi
  if command -v fuser >/dev/null 2>&1; then
    for lock in "${files[@]}"; do
      [[ -e "$lock" ]] || continue
      if sudo -n fuser "$lock" >/dev/null 2>&1; then
        return 0
      fi
    done
    return 1
  fi
  apt_processes_running
}

# apt_processes_running: 0 when apt, apt-get, dpkg or unattended-upgrades is running.
apt_processes_running() {
  local name
  for name in apt apt-get dpkg unattended-upgr; do
    if pgrep -x "$name" >/dev/null 2>&1; then
      return 0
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
