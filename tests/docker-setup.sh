#!/usr/bin/env bash
# script/docker-setup. Behaviour runs against fakes (sudo, apt-get, dpkg-query,
# systemctl, getent, usermod) on PATH and a temporary /etc/docker, so it needs neither
# root nor Debian.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/docker-setup"
[[ -x "$SCRIPT" ]] || fail "script/docker-setup is missing or not executable"

# docker\.sock\b is the socket path; the docker.socket unit, which the TCP-listener check
# reads, is not it.
NO_TOUCH='curl|wget|\| *(ba)?sh|--purge|\bpurge\b|docker\.sock\b'
refute_match "$NO_TOUCH" "$SCRIPT"
grep -qE "$NO_TOUCH" <<<'chmod 666 /var/run/docker.sock' || fail "the guard must still catch docker.sock"
! grep -qE "$NO_TOUCH" <<<'systemctl cat docker.socket' || fail "the guard must not flag the docker.socket unit"
assert_match 'docker conflicts' "$ROOT/bootstrap"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
mkdir -p "$bin"

cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
if [[ "${1:-}" == -n ]]; then
  [[ ! -e "$FAKE_STATE/sudo-needs-password" ]] || exit 1
  shift
fi
exec "$@"
FAKE
# apt-get remove -y PKG...: forget the packages for the fake dpkg-query.
cat >"$bin/apt-get" <<'FAKE'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >>"$FAKE_LOG"
if [[ "${1:-}" == remove ]]; then
  shift
  for arg in "$@"; do [[ "$arg" == -* ]] || sed -i.bak "/^${arg}\$/d" "$FAKE_INSTALLED"; done
fi
FAKE
cat >"$bin/dpkg-query" <<'FAKE'
#!/usr/bin/env bash
pkg="${*: -1}"
if grep -qx -- "$pkg" "$FAKE_INSTALLED" 2>/dev/null; then printf 'install ok installed'; else exit 1; fi
FAKE
# systemctl: enabled/active are marker files; enable --now sets both, restart is logged.
cat >"$bin/systemctl" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  is-enabled) [[ -e "$FAKE_STATE/enabled" ]] ;;
  is-active) [[ -e "$FAKE_STATE/active" ]] ;;
  enable) touch "$FAKE_STATE/enabled" "$FAKE_STATE/active" ;;
  restart) ;;
  cat) # docker.socket from FAKE_STATE/socket, docker (the service) from FAKE_STATE/unit
    if [[ "${2:-}" == docker.socket ]]; then
      cat "$FAKE_STATE/socket" 2>/dev/null || exit 1
    else
      cat "$FAKE_STATE/unit" 2>/dev/null || exit 1
    fi
    ;;
  *) exit 2 ;;
esac
FAKE
# iptables backends: marker files in FAKE_STATE make one fail. The default is that all work.
for ipt in iptables iptables-legacy iptables-nft; do
  cat >"$bin/$ipt" <<FAKE
#!/usr/bin/env bash
[[ ! -e "\$FAKE_STATE/$ipt.fail" ]]
FAKE
done
# update-alternatives --query iptables: prints the Value: line from a state file, else nothing.
cat >"$bin/update-alternatives" <<'FAKE'
#!/usr/bin/env bash
printf 'update-alternatives %s\n' "$*" >>"$FAKE_LOG.ua"
[[ "$1" == --query ]] && cat "$FAKE_STATE/alternatives" 2>/dev/null
exit 0
FAKE
cat >"$bin/getent" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == group && "$2" == docker ]] || exit 2
[[ -e "$FAKE_STATE/nogroup" ]] && exit 2
printf 'docker:x:999:%s\n' "$(cat "$FAKE_STATE/members" 2>/dev/null)"
FAKE
cat >"$bin/usermod" <<'FAKE'
#!/usr/bin/env bash
# usermod -aG docker USER
printf '%s\n' "$3" >>"$FAKE_STATE/members"
FAKE
chmod +x "$bin"/*

LOG="$tmp/fake.log"
fresh() {
  rm -rf "${tmp:?}/etc" "${tmp:?}/state"
  mkdir -p "$tmp/etc" "$tmp/state"
  : >"$LOG"
  : >"$tmp/installed"
}
run() {
  STATUS=0
  OUT="$(
    PATH="$bin:$PATH" FAKE_LOG="$LOG" FAKE_INSTALLED="$tmp/installed" FAKE_STATE="$tmp/state" \
      DOCKER_DAEMON_JSON="$tmp/etc/docker/daemon.json" DOCKER_SETUP_USER=alice "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
# Counts sudo calls except the read-only probes: `sudo -n true`, and `iptables -L -n` (as
# `sudo -n` in --check, plain in apply).
sudo_calls() { grep '^sudo ' "$LOG" | grep -vcE '^sudo (-n )?(true$|iptables(-legacy|-nft)? -L -n$)' || true; }
JSON='{"log-driver": "local"}'
PROF=core,runtime-docker

# Usage errors exit 1 and change nothing.
for args in '' '--bogus' '--check' '--profiles' '--profiles --check'; do
  fresh
  # shellcheck disable=SC2086  # deliberate split of the argument string
  run $args
  [[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 ]] || fail "docker-setup '$args' should exit 1 without sudo, got $STATUS"
done

# Not selected: nothing runs, in every mode, even with conflicting packages installed.
fresh
printf 'docker.io\n' >"$tmp/installed"
for mode in '' --check --remove-conflicts; do
  # shellcheck disable=SC2086
  run --profiles core,dev $mode
  [[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 && ! -e "$tmp/etc/docker" ]] ||
    fail "runtime-docker not selected: '$mode' must do nothing: $OUT"
done

# --remove-conflicts asks apt-get to remove only the installed conflicting packages.
fresh
printf 'docker.io\nvim\n' >"$tmp/installed"
run --profiles "$PROF" --remove-conflicts
[[ "$STATUS" -eq 0 ]] || fail "--remove-conflicts failed: $OUT"
grep -qx 'sudo apt-get remove -y docker.io' "$LOG" || fail "docker.io was not removed alone: $(cat "$LOG")"
[[ "$(sudo_calls)" -eq 1 ]] || fail "--remove-conflicts made other sudo calls: $(cat "$LOG")"
[[ ! -e "$tmp/etc/docker/daemon.json" && ! -e "$tmp/state/enabled" ]] || fail "--remove-conflicts must not configure docker"
grep -qx vim "$tmp/installed" || fail "an unrelated package was removed by the fake apt-get"
: >"$LOG"
run --profiles "$PROF" --remove-conflicts
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "--remove-conflicts again should do nothing: $OUT"

# --check: a conflicting package is drift, and no sudo runs.
fresh
printf 'podman-docker\n' >"$tmp/installed"
run --profiles "$PROF" --remove-conflicts --check
[[ "$STATUS" -eq 1 && "$OUT" == *podman-docker* && "$(sudo_calls)" -eq 0 ]] || fail "--remove-conflicts --check should flag podman-docker: $OUT"

# --check on an unconfigured machine names every item, with no sudo.
fresh
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$(sudo_calls)" -eq 0 ]] || fail "--check on a bare machine should fail without sudo: $OUT"
for item in 'daemon.json' 'not enabled' 'not active' 'docker group'; do
  [[ "$OUT" == *"$item"* ]] || fail "--check does not report '$item': $OUT"
done

# Full apply: conflicts removed FIRST, daemon.json exact, enabled and started, group added.
fresh
printf 'docker.io\npodman-docker\n' >"$tmp/installed"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "apply failed ($STATUS): $OUT"
[[ "$(sed -n 1p "$LOG")" == 'sudo apt-get remove -y docker.io podman-docker' ]] || fail "conflicts must be removed first: $(cat "$LOG")"
[[ "$(cat "$tmp/etc/docker/daemon.json")" == "$JSON" ]] || fail "daemon.json content wrong: $(cat "$tmp/etc/docker/daemon.json")"
grep -qx 'sudo systemctl enable --now docker' "$LOG" || fail "docker was not enabled and started: $(cat "$LOG")"
grep -qx 'sudo usermod -aG docker alice' "$LOG" || fail "alice was not added to the docker group: $(cat "$LOG")"
[[ "$OUT" == *'next login'* && "$OUT" == *root-equivalent* ]] || fail "the group warning must say next login and root-equivalent: $OUT"
[[ -z "$(find "$tmp/etc/docker" -name 'daemon.json.backup.*')" ]] || fail "a fresh daemon.json needs no backup"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* ]] || fail "--check after apply should pass: $OUT"

# Idempotent: a second run makes no sudo call at all.
: >"$LOG"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "second run should not call sudo: $(cat "$LOG")"

# A different daemon.json is backed up (with its content) then replaced; running dockerd restarts.
fresh
mkdir -p "$tmp/etc/docker"
printf '{"log-driver": "json-file"}\n' >"$tmp/etc/docker/daemon.json"
touch "$tmp/state/enabled" "$tmp/state/active"
printf 'alice\n' >"$tmp/state/members"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "replace run failed: $OUT"
[[ "$(cat "$tmp/etc/docker/daemon.json")" == "$JSON" ]] || fail "daemon.json was not replaced"
bk="$(find "$tmp/etc/docker" -name 'daemon.json.backup.*')"
[[ -n "$bk" && "$(cat "$bk")" == '{"log-driver": "json-file"}' ]] || fail "the old daemon.json was not backed up intact"
grep -qx 'sudo systemctl restart docker' "$LOG" || fail "a running dockerd must restart for the new config: $(cat "$LOG")"
refute_match 'usermod|enable --now' "$LOG"

# daemon.json that is a superset with log-driver local (nvidia-ctk adds "runtimes")
# matches: no write, no restart. Another log-driver or invalid JSON does not.
fresh
mkdir -p "$tmp/etc/docker"
printf '{"runtimes": {"nvidia": {"path": "nvidia-container-runtime"}}, "log-driver": "local"}\n' >"$tmp/etc/docker/daemon.json"
touch "$tmp/state/enabled" "$tmp/state/active"
printf 'alice\n' >"$tmp/state/members"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* ]] || fail "a superset with log-driver local should match: $OUT"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "a superset must cause no write and no restart: $(cat "$LOG")"
grep -q nvidia "$tmp/etc/docker/daemon.json" || fail "the superset daemon.json was modified"
for bad in '{"runtimes": {}, "log-driver": "json-file"}' '{"runtimes": {}}' 'not json' '["log-driver", "local"]' ''; do
  printf '%s\n' "$bad" >"$tmp/etc/docker/daemon.json"
  run --profiles "$PROF" --check
  [[ "$STATUS" -eq 1 && "$OUT" == *daemon.json* ]] || fail "'$bad' must not match: $OUT"
done
printf 'not json\n' >"$tmp/etc/docker/daemon.json"
run --profiles "$PROF"
[[ "$(cat "$tmp/etc/docker/daemon.json")" == "$JSON" ]] || fail "invalid JSON should be replaced"
[[ -n "$(find "$tmp/etc/docker" -name 'daemon.json.backup.*')" ]] || fail "invalid JSON should be backed up first"
grep -qx 'sudo systemctl restart docker' "$LOG" || fail "replacing daemon.json must restart a running dockerd"

# The group is added only when missing, and only for this user.
fresh
printf 'bob\n' >"$tmp/state/members"
run --profiles "$PROF"
grep -qx 'sudo usermod -aG docker alice' "$LOG" || fail "alice should be added when only bob is a member"
fresh
printf 'bob,alice\n' >"$tmp/state/members"
run --profiles "$PROF"
refute_match 'usermod' "$LOG"
fresh
touch "$tmp/state/nogroup"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *apt-vendor* ]] || fail "a missing docker group should point at apt-vendor: $OUT"

# Never as root: EUID is readonly, so assert statically that the guard sits after the
# --check branch (which needs no privilege) and before the first sudo call.
guard="$(grep -n '^require_not_root$' "$SCRIPT" | cut -d: -f1)"
# shellcheck disable=SC2016  # a literal source line, not an expansion
checkend="$(grep -n -F '  exit "$drift"' "$SCRIPT" | cut -d: -f1)"
firstsudo="$(grep -n 'sudo ' "$SCRIPT" | grep -v -e '^[0-9]*:#' -e printf | head -n1 | cut -d: -f1)"
[[ -n "$guard" && -n "$checkend" && -n "$firstsudo" && "$checkend" -lt "$guard" && "$guard" -lt "$firstsudo" ]] ||
  fail "require_not_root must follow the --check branch and precede the first sudo call"

# iptables backend. The fakes come from the happy path above: all backends work.
alt_nft='Value: /usr/sbin/iptables-nft'
fresh
printf '%s\n' "$alt_nft" >"$tmp/state/alternatives"
touch "$tmp/state/iptables.fail"
run --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'sudo update-alternatives --set iptables /usr/sbin/iptables-legacy'* ]] ||
  fail "a broken nft backend must name the legacy switch: $OUT"
refute_match 'update-alternatives --set|systemctl enable' "$LOG"
[[ ! -e "$tmp/state/enabled" ]] || fail "docker must not be enabled when iptables is broken"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'drift: iptables (iptables-nft) does not work on this kernel'* ]] ||
  fail "--check should flag the broken backend: $OUT"

# --check with sudo needing a password: a note, not a false kernel diagnosis, and no drift.
fresh
touch "$tmp/state/sudo-needs-password" "$tmp/state/enabled" "$tmp/state/active"
printf 'alice\n' >"$tmp/state/members"
mkdir -p "$tmp/etc/docker"
printf '%s\n' "$JSON" >"$tmp/etc/docker/daemon.json"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" == *"note: iptables not checked: sudo needs a password (run 'sudo -v' first)"* && "$OUT" != *'does not work'* ]] ||
  fail "--check without sudo must note, not blame the kernel: $STATUS $OUT"

# An empty alternatives answer means nft (Ubuntu's default).
fresh
touch "$tmp/state/iptables.fail"
run --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'/usr/sbin/iptables-legacy'* ]] || fail "empty alternatives should mean nft: $OUT"

# Current backend legacy and broken: the other one is nft.
fresh
printf 'Value: /usr/sbin/iptables-legacy\n' >"$tmp/state/alternatives"
touch "$tmp/state/iptables.fail"
run --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'sudo update-alternatives --set iptables /usr/sbin/iptables-nft'* ]] ||
  fail "a broken legacy backend must name the nft switch: $OUT"

# Neither works.
fresh
touch "$tmp/state/iptables.fail" "$tmp/state/iptables-legacy.fail" "$tmp/state/iptables-nft.fail"
run --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'Neither iptables-nft nor iptables-legacy works'* ]] || fail "both broken: $OUT"
refute_match 'systemctl enable' "$LOG"

# No iptables binary at all: a PATH holding only the fakes bin minus iptables, and the tools
# the script needs, so a real iptables on the test host cannot leak in.
nobin="$tmp/nobin"
mkdir -p "$nobin"
for t in "$bin"/*; do [[ "${t##*/}" == iptables ]] || ln -sf "$t" "$nobin/"; done
for t in bash env awk grep sed cat date mktemp dirname id rm cp mkdir tr cut head uname touch python3 install basename sort; do
  p="$(command -v "$t" 2>/dev/null || true)"
  [[ -z "$p" || "$p" != /* ]] || ln -sf "$p" "$nobin/$t"
done
fresh
mkdir -p "$tmp/etc/docker"
printf '%s\n' "$JSON" >"$tmp/etc/docker/daemon.json"
noipt() {
  STATUS=0
  OUT="$(
    PATH="$nobin" FAKE_LOG="$LOG" FAKE_INSTALLED="$tmp/installed" FAKE_STATE="$tmp/state" \
      DOCKER_DAEMON_JSON="$tmp/etc/docker/daemon.json" DOCKER_SETUP_USER=alice "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
noipt --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'iptables is not installed'* && "$OUT" == *'./bootstrap apply'* ]] || fail "no iptables binary must stop apply: $OUT"
noipt --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'drift: iptables is not installed'* ]] || fail "--check without iptables: $OUT"

# A TCP listener: in daemon.json, or in the unit's ExecStart.
fresh
mkdir -p "$tmp/etc/docker"
printf '{"log-driver":"local","hosts":["tcp://0.0.0.0:2375"]}\n' >"$tmp/etc/docker/daemon.json"
touch "$tmp/state/enabled" "$tmp/state/active"
printf 'alice\n' >"$tmp/state/members"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'listens on tcp://0.0.0.0:2375'* ]] || fail "daemon.json hosts tcp must be drift: $OUT"
[[ "$OUT" != *'log-driver is not local'* ]] || fail "a hosts key must not break daemon_json_matches: $OUT"
run --profiles "$PROF"
[[ "$STATUS" -ne 0 && "$OUT" == *'tcp://0.0.0.0:2375'* ]] || fail "apply must refuse a tcp listener: $OUT"
fresh
mkdir -p "$tmp/etc/docker"
printf '%s\n' "$JSON" >"$tmp/etc/docker/daemon.json"
touch "$tmp/state/enabled" "$tmp/state/active"
printf 'alice\n' >"$tmp/state/members"
printf '[Service]\nExecStart=\nExecStart=/usr/bin/dockerd -H fd:// -H tcp://127.0.0.1:2375\n' >"$tmp/state/unit"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'tcp://127.0.0.1:2375'* ]] || fail "a unit tcp listener must be drift: $OUT"
rm "$tmp/state/unit"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 ]] || fail "no listener, all in place: $OUT"
# Socket activation: docker.socket's ListenStream= values that are not absolute paths (a
# port, host:port or [addr]:port) are TCP listeners too. A path and an empty reset are not.
printf '# /usr/lib/systemd/system/docker.socket\n[Socket]\nListenStream=/run/docker.sock\n' >"$tmp/state/socket"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 ]] || fail "a unix-socket docker.socket is not a tcp listener: $OUT"
for listen in 2375 0.0.0.0:2375 '[::]:2376'; do
  printf '[Socket]\nListenStream=\nListenStream=/run/docker.sock\nListenStream=%s\n' "$listen" >"$tmp/state/socket"
  run --profiles "$PROF" --check
  [[ "$STATUS" -eq 1 && "$OUT" == *"drift: dockerd listens on tcp://$listen; remove it (no TCP listener)"* ]] ||
    fail "docker.socket ListenStream=$listen must be drift: $OUT"
  [[ "$(grep -c 'listens on' <<<"$OUT")" -eq 1 ]] || fail "only ListenStream=$listen is a tcp listener: $OUT"
  run --profiles "$PROF"
  [[ "$STATUS" -ne 0 && "$OUT" == *"tcp://$listen"* ]] || fail "apply must refuse docker.socket ListenStream=$listen: $OUT"
done
# An empty ListenStream= clears the values before it, as systemd does.
printf '[Socket]\nListenStream=2375\nListenStream=\nListenStream=/run/docker.sock\n' >"$tmp/state/socket"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 ]] || fail "a ListenStream= reset must clear the earlier tcp value: $OUT"
rm "$tmp/state/socket"

# The WSL group warning names the terminate step.
fresh
STATUS=0
OUT="$(PATH="$bin:$PATH" FAKE_LOG="$LOG" FAKE_INSTALLED="$tmp/installed" FAKE_STATE="$tmp/state" WSL_DISTRO_NAME=dev \
  DOCKER_DAEMON_JSON="$tmp/etc/docker/daemon.json" DOCKER_SETUP_USER=alice "$SCRIPT" --profiles "$PROF" 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 && "$OUT" == *"run 'wsl --terminate dev' from Windows."* ]] || fail "WSL group warning: $OUT"

# update-alternatives --set appears in the script only inside a message (comments aside).
while IFS= read -r line; do
  [[ "$line" == *die* || "$line" == *printf* || "$line" == *echo* ]] || fail "update-alternatives --set outside a message: $line"
done < <(grep -n 'update-alternatives --set' "$SCRIPT" | grep -v '^[0-9]*:#')

echo 'docker-setup tests passed.'
