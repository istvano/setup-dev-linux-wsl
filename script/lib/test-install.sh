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

# substrate_setting NAME DEFAULT: print a substrate setting the way script/docker-substrate
# resolves it: the environment first, else the last NAME=value line of substrate.env, else
# DEFAULT. docker-substrate keeps no shared helper for this, so the names, the file path and
# the defaults are repeated here; only the lookup is read-only.
substrate_setting() {
  local file="${XDG_CONFIG_HOME:-$HOME/.config}/setup-dev-linux-wsl/substrate.env" line value=""
  if [[ -n "${!1:-}" ]]; then
    printf '%s\n' "${!1}"
    return 0
  fi
  if [[ -f "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^$1=([A-Za-z0-9._:/-]+)$ ]] && value="${BASH_REMATCH[1]}"
    done <"$file"
  fi
  printf '%s\n' "${value:-$2}"
}

# smoke_cleanup: remove what the smoke step may have created. Errors are logged, never
# fatal. Each is attempted until its own explicit removal has succeeded.
smoke_cleanup() {
  local status=$?
  if ((smoke_cluster_pending)); then
    k3d cluster delete test-install-smoke ||
      printf 'smoke: cleanup could not delete cluster test-install-smoke\n' >&2
  fi
  if ((smoke_web_pending)); then
    docker rm -f test-install-web >/dev/null ||
      printf 'smoke: cleanup could not remove container test-install-web\n' >&2
  fi
  return "$status"
}

# smoke_wait SECONDS INTERVAL COMMAND...: run COMMAND until it succeeds, at most SECONDS.
smoke_wait() {
  local limit="$1" interval="$2" start=$SECONDS
  shift 2
  until "$@"; do
    ((SECONDS - start < limit)) || return 1
    sleep "$interval"
  done
}

# smoke_nodes_ready CONTEXT: success when the cluster lists nodes and all are Ready.
smoke_nodes_ready() {
  local nodes line name state rest
  nodes="$(kubectl --context "$1" get nodes --no-headers 2>/dev/null)" || return 1
  [[ -n "$nodes" ]] || return 1
  while IFS= read -r line; do
    read -r name state rest <<<"$line"
    [[ "$state" == Ready ]] || return 1
  done <<<"$nodes"
}

# smoke_run NETWORK REGISTRY WANT_K3D: the smoke step, meant to run in a fresh login shell
# (docker group active). A throwaway k3d cluster on the substrate network, then an nginx
# container published on loopback only. Cleanup runs on failure and on interruption; the
# traps are this shell's own, so the caller's single result line is unaffected.
smoke_run() {
  local network="$1" registry="$2" want_k3d="$3"
  local interval="${TEST_INSTALL_SMOKE_INTERVAL:-5}"
  local node_timeout="${TEST_INSTALL_SMOKE_NODE_TIMEOUT:-300}"
  local http_timeout="${TEST_INSTALL_SMOKE_HTTP_TIMEOUT:-60}"
  local -a create=(k3d cluster create test-install-smoke --network "$network" --wait --timeout 300s)
  smoke_cluster_pending=$want_k3d
  smoke_web_pending=1
  trap smoke_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP

  if ((want_k3d)); then
    [[ -z "$registry" ]] || create+=(--registry-use "$registry")
    printf '==> smoke: k3d cluster on %s\n' "$network"
    "${create[@]}" || {
      printf 'smoke: k3d cluster create failed\n' >&2
      return 1
    }
    smoke_wait "$node_timeout" "$interval" smoke_nodes_ready k3d-test-install-smoke || {
      printf 'smoke: nodes not Ready within %ss\n' "$node_timeout" >&2
      return 1
    }
    k3d cluster delete test-install-smoke || {
      printf 'smoke: k3d cluster delete failed\n' >&2
      return 1
    }
    smoke_cluster_pending=0
  fi

  printf '==> smoke: container published on 127.0.0.1:8080\n'
  docker run -d --name test-install-web -p 127.0.0.1:8080:80 nginx:stable >/dev/null || {
    printf 'smoke: docker run failed\n' >&2
    return 1
  }
  smoke_wait "$http_timeout" "$interval" curl -fsS -o /dev/null http://127.0.0.1:8080/ || {
    printf 'smoke: http://127.0.0.1:8080/ not answering within %ss\n' "$http_timeout" >&2
    return 1
  }
  docker rm -f test-install-web >/dev/null || {
    printf 'smoke: docker rm failed\n' >&2
    return 1
  }
  smoke_web_pending=0
}
