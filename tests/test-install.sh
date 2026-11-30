#!/usr/bin/env bash
# script/test-install and its subnet helpers. Runs the real script in a temporary copy of
# the layout, with a fake bootstrap, script/verify, sudo, getent, systemctl and cloud-init
# that log their argv and exit with a status chosen by the environment. The fake sudo
# treats -i as sudo and sudo-rs do, so a `$` handed to the login shell fails here too.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/test-install"
LIB="$ROOT/script/lib/test-install.sh"
[[ -x "$SCRIPT" ]] || fail "script/test-install is missing or not executable"
[[ -f "$LIB" ]] || fail "script/lib/test-install.sh is missing"

refute_match 'rm -rf|--force' "$SCRIPT" "$LIB"
assert_match '^  test-install$' "$ROOT/script/test"

# Static: nothing handed to `sudo ... -i` carries a `$`. sudo -i rebuilds the command for
# the login shell escaping all but letters, digits, _ - and $, so a `$` is expanded there,
# where sudo has reset the environment. One sudo -i call, in as_login_user, which refuses a
# `$` at run time; every caller passes a variable whose assignments build no literal `$`
# (no `\$` inside double quotes, no `$` inside single quotes).
mapfile -t sudo_i < <(grep -nE '^[^#]*sudo -n [^#]*-i( |$)' "$SCRIPT")
# shellcheck disable=SC2016 # the pattern matches source text
if ((${#sudo_i[@]} != 1)) || [[ "${sudo_i[0]}" != *'-i bash -c "$1"' ]]; then
  fail "sudo -i must appear once, as as_login_user's \`-i bash -c \"\$1\"\`: ${sudo_i[*]}"
fi
# shellcheck disable=SC2016 # the patterns match source text
mapfile -t login_vars < <(grep -oE '^[^#]*as_login_user "\$[a-z_]+"' "$SCRIPT" | sed -E 's/.*"\$([a-z_]+)"$/\1/')
((${#login_vars[@]} >= 2)) || fail "expected as_login_user calls for verify and smoke, found: ${login_vars[*]}"
refute_match '^[^#]*as_login_user [^"]|^[^#]*as_login_user "[^$]' "$SCRIPT"
# ERE: a backslash before a `$`, or a `$` after an opening single quote.
literal_dollar='\\\$'"|'[^']*"'\$'
for var in "${login_vars[@]}"; do
  grep -qE "^[[:space:]]*$var\\+?=" "$SCRIPT" || fail "no assignment of $var found"
  refute_match "^[[:space:]]*$var\\+?=.*($literal_dollar)" "$SCRIPT"
done

# --- Pure helpers (common.sh first: it narrows IFS, which the helpers must survive)
# shellcheck source=script/lib/common.sh
source "$ROOT/script/lib/common.sh"
# shellcheck source=script/lib/test-install.sh
source "$LIB"
cidr_overlap 172.30.16.0/20 172.30.0.0/16 || fail "172.30.16.0/20 should overlap 172.30.0.0/16"
cidr_overlap 172.30.0.0/16 172.30.16.0/20 || fail "overlap should be symmetric"
cidr_overlap 172.0.0.0/8 172.31.0.0/16 || fail "a /8 should contain a /16"
refute_command "172.29.0.0/16 must not overlap 172.30.0.0/16" cidr_overlap 172.29.0.0/16 172.30.0.0/16
refute_command "a malformed CIDR must not overlap" cidr_overlap nonsense 172.30.0.0/16

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"
}
# Route forms docker-substrate understands: bare host route, typed routes (shared parser).
assert_eq "$(route_cidrs $'default via 10.0.0.1 dev eth0\n172.30.1.5 dev eth0 scope link\nblackhole 172.29.0.0/16\nunreachable 172.28.0.0/16\nprohibit 172.27.0.0/16\nthrow 172.26.0.0/16\nunicast 172.25.0.0/16 dev x\n\n10.0.0.0/24 dev eth0' | paste -sd, -)" \
  "172.30.1.5,172.29.0.0/16,172.28.0.0/16,172.27.0.0/16,172.26.0.0/16,172.25.0.0/16,10.0.0.0/24" "route_cidrs forms"
assert_eq "$(substrate_subnet_choice '172.30.1.5 dev eth0 scope link' 172.30.0.0/16)" \
  172.31.0.0/16 "a bare host route inside the default overrides it"
assert_eq "$(substrate_subnet_choice 'blackhole 172.30.0.0/16' 172.30.0.0/16)" \
  172.31.0.0/16 "a blackhole route overrides the default"
assert_eq "$(substrate_subnet_choice $'unreachable 172.31.0.0/16\nprohibit 172.30.0.0/16\nthrow 172.29.4.0/24' 172.30.0.0/16)" \
  172.28.0.0/16 "typed routes block candidates"

assert_eq "$(substrate_subnet_choice $'default via 10.0.0.1 dev eth0\n10.0.0.0/24 dev eth0' 172.30.0.0/16)" \
  172.30.0.0/16 "no clash keeps the default"
assert_eq "$(substrate_subnet_choice '172.30.16.0/20 dev eth0 proto kernel' 172.30.0.0/16)" \
  172.31.0.0/16 "clash picks 172.31"
assert_eq "$(substrate_subnet_choice $'172.31.32.0/20 dev eth0\n172.30.16.0/20 dev docker0' 172.30.0.0/16)" \
  172.29.0.0/16 "172.31 and 172.30 taken pick 172.29"
assert_eq "$(substrate_subnet_choice $'172.31.0.0/16 dev a\n172.30.0.0/16 dev b\n172.29.0.0/16 dev c' 172.30.0.0/16)" \
  172.28.0.0/16 "next candidate is 172.28"
all="$(printf '172.%s.0.0/16 dev x\n' $(seq 16 31))"
refute_command "no free /16 must fail" substrate_subnet_choice "$all" 172.30.0.0/16

# apt_locks_held probes: fuser path (through sudo) and the process-check fallback. Fakes are
# executables on a per-call PATH, set as a prefix assignment.
fakebin="$(mktemp -d)"
nofuser="$(mktemp -d)"
lockfile="$fakebin/lock"
touch "$lockfile"
export TEST_INSTALL_LOCK_FILES="$lockfile"
printf '#!/bin/sh\nshift\nexec "$@"\n' >"$fakebin/sudo"
printf '#!/bin/sh\nexit 0\n' >"$fakebin/fuser"
chmod +x "$fakebin/sudo" "$fakebin/fuser"
PATH="$fakebin:$PATH" apt_locks_held || fail "fuser reporting a holder should read as held"
printf '#!/bin/sh\nexit 1\n' >"$fakebin/fuser"
if PATH="$fakebin:$PATH" apt_locks_held; then fail "fuser reporting no holder should read as free"; fi
# shellcheck disable=SC2016 # the fake's $2 is for the fake to expand
printf '#!/bin/sh\n[ "$2" = dpkg ]\n' >"$nofuser/pgrep"
chmod +x "$nofuser/pgrep"
PATH="$nofuser" apt_locks_held || fail "without fuser, a running dpkg should read as held"
printf '#!/bin/sh\nexit 1\n' >"$nofuser/pgrep"
if PATH="$nofuser" apt_locks_held; then fail "without fuser, no apt process should read as free"; fi
# unattended-upgrades by its command line: a run is held; the permanent
# unattended-upgrade-shutdown, whose 15-character name is the same, is not.
# shellcheck disable=SC2016 # the fake's $1 and $2 are for the fake to expand
printf '#!/bin/sh\n[ "$1" = -f ] && [ "$2" = %s ]\n' "'/usr/bin/unattended-upgrade( |\$)'" >"$nofuser/pgrep"
PATH="$nofuser" apt_locks_held || fail "without fuser, a running unattended-upgrade should read as held"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1 $2" = "-x unattended-upgr" ]\n' >"$nofuser/pgrep"
if PATH="$nofuser" apt_locks_held; then fail "a process named unattended-upgr (the shutdown helper) must not read as held"; fi
printf '/usr/bin/python3 /usr/bin/unattended-upgrade\n' | grep -qE "$UNATTENDED_UPGRADE_PATTERN" ||
  fail "the pattern must match an unattended-upgrade run"
printf '/usr/bin/python3 /usr/bin/unattended-upgrade --download-only\n' | grep -qE "$UNATTENDED_UPGRADE_PATTERN" ||
  fail "the pattern must match an unattended-upgrade run with arguments"
if printf '/usr/bin/python3 /usr/share/unattended-upgrades/unattended-upgrade-shutdown --wait-for-signal\n' |
  grep -qE "$UNATTENDED_UPGRADE_PATTERN"; then
  fail "the pattern must not match unattended-upgrade-shutdown"
fi
unset TEST_INSTALL_LOCK_FILES
rm -rf "$fakebin" "$nofuser"

# in_cloud_final_stage reads this process's cgroup.
cg="$(mktemp)"
printf '0::/system.slice/cloud-final.service\n' >"$cg"
TEST_INSTALL_CGROUP_FILE="$cg" in_cloud_final_stage || fail "a cloud-final.service cgroup should be detected"
printf '0::/system.slice/run-u12.service\n' >"$cg"
if TEST_INSTALL_CGROUP_FILE="$cg" in_cloud_final_stage; then fail "a transient unit is not cloud-final"; fi
if TEST_INSTALL_CGROUP_FILE="$cg.absent" in_cloud_final_stage; then fail "an unreadable cgroup file is not cloud-final"; fi
rm -f "$cg"

# --- The script, against fakes
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tree="$tmp/repo"
bin="$tmp/bin"
mkdir -p "$tree/script/lib" "$bin"
cp "$SCRIPT" "$tree/script/test-install"
cp "$LIB" "$tree/script/lib/test-install.sh"
cp "$ROOT/script/lib/routes.sh" "$tree/script/lib/routes.sh"
cp "$ROOT/script/lib/common.sh" "$tree/script/lib/common.sh"
cp "$ROOT/script/lib/profiles.sh" "$tree/script/lib/profiles.sh"
cp "$ROOT/script/docker-substrate" "$tree/script/docker-substrate"
brewbin="$tmp/brew/bin"
mkdir -p "$brewbin"
LOG="$tmp/fake.log"
export FAKE_LOG="$LOG"

cat >"$tree/bootstrap" <<'FAKE'
#!/usr/bin/env bash
n=$(grep -c '^bootstrap ' "$FAKE_LOG" 2>/dev/null || true)
printf 'bootstrap %s\n' "$*" >>"$FAKE_LOG"
printf 'bootstrap-env SUBSTRATE_NETWORK_SUBNET=%s\n' "${SUBSTRATE_NETWORK_SUBNET:-}" >>"$FAKE_LOG"
((n == 0)) && exit "${FAKE_BOOTSTRAP1:-0}"
exit "${FAKE_BOOTSTRAP2:-0}"
FAKE
cat >"$tree/script/verify" <<'FAKE'
#!/usr/bin/env bash
printf 'verify %s subnet=%s\n' "$*" "${SUBSTRATE_NETWORK_SUBNET:-}" >>"$FAKE_LOG"
exit "${FAKE_VERIFY:-0}"
FAKE
# sudo [-n] [-u USER] [-i] CMD...: log, then run CMD. With -i it does what sudo and sudo-rs
# do: join the arguments into one string for the login shell, backslash-escaping every
# character but letters, digits, _ - and $, so the login shell expands any `$` left in it.
# It also resets the environment the way that matters here: nothing the caller set for the
# substrate or the smoke step survives into the login shell.
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
[[ -z "${FAKE_SUDO_FAIL:-}" ]] || exit 1
[[ -z "${FAKE_SUDO_KILL:-}" ]] || kill -TERM $PPID
login=0
while [[ "${1:-}" == -* ]]; do
  case "$1" in
    -u) shift 2 ;;
    -i)
      login=1
      shift
      ;;
    *) shift ;;
  esac
done
((login)) || exec "$@"
escaped=""
for arg in "$@"; do
  part=""
  for ((i = 0; i < ${#arg}; i++)); do
    c="${arg:i:1}"
    if [[ "$c" == [A-Za-z0-9_\$-] ]]; then
      part+="$c"
    else
      part+="\\$c"
    fi
  done
  escaped+="${escaped:+ }$part"
done
while IFS= read -r name; do
  unset "$name"
done < <(compgen -e | grep -E '^(SUBSTRATE_|TEST_INSTALL_SMOKE_)' || true)
exec bash -c "$escaped"
FAKE
# getent passwd USER: this user's home is $HOME unless the case says otherwise.
cat >"$bin/getent" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == passwd && -z "${FAKE_GETENT_FAIL:-}" ]] || exit 2
printf '%s:x:1000:1000::%s:/bin/bash\n' "$2" "${FAKE_PASSWD_HOME:-$HOME}"
FAKE
# systemctl stop UNIT: log; FAKE_SYSTEMCTL_FAIL names a unit that will not stop.
cat >"$bin/systemctl" <<'FAKE'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$FAKE_LOG"
[[ "${2:-}" != "${FAKE_SYSTEMCTL_FAIL:-}" ]]
FAKE
cat >"$bin/cloud-init" <<'FAKE'
#!/usr/bin/env bash
printf 'cloud-init %s\n' "$*" >>"$FAKE_LOG"
[[ -z "${FAKE_CLOUDINIT_SLEEP:-}" ]] || exec sleep "$FAKE_CLOUDINIT_SLEEP"
FAKE
# Smoke fakes: each logs its argv; the environment picks success or failure.
cat >"$brewbin/k3d" <<'FAKE'
#!/usr/bin/env bash
printf 'k3d %s\n' "$*" >>"$FAKE_LOG"
[[ "$1 $2" != "cluster create" || -z "${FAKE_K3D_CREATE_FAIL:-}" ]]
FAKE
cat >"$brewbin/kubectl" <<'FAKE'
#!/usr/bin/env bash
printf 'kubectl %s\n' "$*" >>"$FAKE_LOG"
if [[ -n "${FAKE_NODE_NOTREADY:-}" ]]; then
  printf 'node-a   Ready      control-plane   1m   v1\nnode-b   NotReady   <none>   1m   v1\n'
else
  printf 'node-a   Ready   control-plane   1m   v1\n'
fi
FAKE
cat >"$bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
[[ "$1" != run || -z "${FAKE_DOCKER_RUN_FAIL:-}" ]]
FAKE
cat >"$bin/curl" <<'FAKE'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"$FAKE_LOG"
[[ -z "${FAKE_CURL_FAIL:-}" ]]
FAKE
# k3d and kubectl exist only under a fake Homebrew prefix that `brew shellenv` adds to PATH.
cat >"$brewbin/brew" <<FAKE
#!/usr/bin/env bash
printf 'export PATH="%s:\$PATH"\\n' "$brewbin"
FAKE
chmod +x "$brewbin/brew" "$brewbin/k3d" "$brewbin/kubectl" "$bin/docker" "$bin/curl"
chmod +x "$tree/bootstrap" "$tree/script/verify" "$tree/script/test-install" "$bin/sudo" "$bin/cloud-init"
chmod +x "$bin/getent" "$bin/systemctl"

# The fake sudo's -i is faithful where it matters: the login shell expands a `$` that
# reaches it, in an environment without the caller's SUBSTRATE_* settings.
# shellcheck disable=SC2016 # the `$` is for the fake login shell to expand
probe="$(FAKE_LOG=/dev/null SUBSTRATE_NETWORK=k3d-lan "$bin/sudo" -n -u me -i bash -c 'printf "<%s>" "$SUBSTRATE_NETWORK"')"
[[ "$probe" == '<>' ]] || fail "fake sudo -i must expand \$ in the login shell, after the reset: got $probe"
probe="$(FAKE_LOG=/dev/null "$bin/sudo" -n -u me -i bash -c "printf '<%s>' a\\ b && printf %s '' x")"
[[ "$probe" == '<a b>x' ]] || fail "fake sudo -i must keep a \$-free command intact: got $probe"

marker="$tmp/marker"
touch "$marker"
export TEST_INSTALL_MARKER="$marker"
export TEST_INSTALL_SMOKE_INTERVAL=0
export TEST_INSTALL_SMOKE_NODE_TIMEOUT=1
export TEST_INSTALL_SMOKE_HTTP_TIMEOUT=1
# The smoke step reads substrate.env from here; keep it away from the operator's own.
export XDG_CONFIG_HOME="$tmp/xdg"
export BREW_PREFIX="$tmp/brew"
# The suite never probes the host's dpkg locks: free unless a lock test says otherwise.
export TEST_INSTALL_LOCKS_HELD_CMD=false
# Nor reads the host's cgroup: an ordinary session unless a case says otherwise.
printf '0::/user.slice/user-1000.slice/session-1.scope\n' >"$tmp/cgroup"
export TEST_INSTALL_CGROUP_FILE="$tmp/cgroup"
export TEST_INSTALL_ROUTES_CMD="printf '10.0.0.0/24 dev eth0\n'"

# run_case [ENV=VALUE...] -- [ARGS...]: run the copy; output in $out, status in $rc, log in $LOG.
run_case() {
  local -a envs=()
  while [[ "$1" != -- ]]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$LOG"
  rc=0
  out="$(env PATH="$bin:$PATH" "${envs[@]}" bash "$tree/script/test-install" "$@" 2>&1)" || rc=$?
}
last_line() { printf '%s\n' "$out" | tail -n 1; }
bootstrap_count() { grep -c '^bootstrap ' "$LOG" || true; }

# No marker: refused before anything runs.
run_case TEST_INSTALL_MARKER="$tmp/absent" --
((rc == 1)) || fail "no marker should exit 1, got $rc"
[[ ! -s "$LOG" ]] || fail "no marker should run nothing: $(cat "$LOG")"
grep -q 'not a test machine' <<<"$out" || fail "no marker message missing: $out"

# SETUP_DEV_TEST_MACHINE=1 stands in for the marker.
run_case TEST_INSTALL_MARKER="$tmp/absent" SETUP_DEV_TEST_MACHINE=1 --
((rc == 0)) || fail "SETUP_DEV_TEST_MACHINE=1 should be accepted, got $rc: $out"

# Marker present but running as root: refused. EUID is readonly, so the copy's is_root is stubbed.
sed -i.bak 's/^is_root() .*/is_root() { return 0; }/' "$tree/script/lib/common.sh"
run_case --
((rc == 1)) || fail "root should exit 1, got $rc"
[[ ! -s "$LOG" ]] || fail "root should run nothing"
grep -q 'normal user' <<<"$out" || fail "root message missing: $out"
cp "$ROOT/script/lib/common.sh" "$tree/script/lib/common.sh"

# Happy path.
run_case --
((rc == 0)) || fail "happy path should exit 0, got $rc: $out"
[[ "$(last_line)" == 'setup-dev-test-install: PASS' ]] || fail "last line: $(last_line)"
((($(bootstrap_count)) == 2)) || fail "bootstrap should run twice"
want='bootstrap apply --target linux --non-interactive --git-name setup-dev test --git-email test-install@example.invalid'
[[ "$(grep '^bootstrap ' "$LOG" | sort -u)" == "$want" ]] || fail "bootstrap args: $(grep '^bootstrap ' "$LOG")"
[[ "$(grep -c '^verify ' "$LOG")" == 1 ]] || fail "verify should run once"
grep -q '^sudo .*-i bash -c' "$LOG" || fail "verify should run through a login shell: $(cat "$LOG")"
grep -q '^verify --target linux subnet=172.30.0.0/16$' "$LOG" || fail "verify args/subnet: $(grep '^verify' "$LOG")"
! grep -q 'not checked: smoke' <<<"$out" || fail "the happy path must run the smoke step: $out"
grep -q '^cloud-init status --wait$' "$LOG" || fail "cloud-init status --wait not called"
[[ "$(grep -n '' "$LOG" | grep -E ':(cloud-init|bootstrap) ' | head -1)" == *cloud-init* ]] || fail "cloud-init must precede bootstrap"
! grep -q 'overridden' <<<"$out" || fail "no note expected without a clash"
! grep -q '^sudo .* -i .*\$' "$LOG" || fail "a \$ reached sudo -i: $(grep '^sudo .* -i ' "$LOG")"
! grep -q 'cloud-init.s final stage' <<<"$out" || fail "an ordinary session is not cloud-init's final stage: $out"
# The periodic apt jobs are stopped, each unit on its own, after the sudo check and
# before bootstrap.
for unit in apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service; do
  grep -qx "sudo -n systemctl stop $unit" "$LOG" || fail "$unit not stopped through sudo -n: $(cat "$LOG")"
  grep -qx "systemctl stop $unit" "$LOG" || fail "systemctl stop $unit not run"
done
[[ "$(grep -nE '^(sudo -n true|sudo -n systemctl|bootstrap )' "$LOG" | cut -d: -f2- | cut -c1-14 | uniq | paste -sd, -)" == 'sudo -n true,sudo -n system,bootstrap appl' ]] ||
  fail "order must be sudo check, stop apt jobs, bootstrap: $(cat "$LOG")"

# Failures.
run_case FAKE_BOOTSTRAP1=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "bootstrap failure: rc=$rc $(last_line)"; fi
((($(bootstrap_count)) == 1)) || fail "second apply must not run after a bootstrap failure"
! grep -q '^verify' "$LOG" || fail "verify must not run after a bootstrap failure"
run_case FAKE_BOOTSTRAP2=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (second apply)' ]]; }; then fail "second apply failure: rc=$rc $(last_line)"; fi
! grep -q '^verify' "$LOG" || fail "verify must not run after a second-apply failure"
run_case FAKE_VERIFY=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (verify)' ]]; }; then fail "verify failure: rc=$rc $(last_line)"; fi

# Smoke step, happy path: default profiles select kubernetes and runtime-docker.
run_case --
((rc == 0)) || fail "smoke happy path: rc=$rc $out"
grep -q '^sudo .*-i bash -c.*smoke' "$LOG" || fail "smoke should run through a login shell: $(grep '^sudo' "$LOG")"
grep -qx 'k3d cluster create test-install-smoke --network k3d-lan --wait --timeout 300s --registry-use k3d-shared-registry:5000' "$LOG" ||
  fail "k3d create: $(grep '^k3d' "$LOG")"
grep -q '^kubectl --context k3d-test-install-smoke --request-timeout=10s get nodes' "$LOG" || fail "nodes not polled"
grep -qx 'k3d cluster delete test-install-smoke' "$LOG" || fail "cluster not deleted"
grep -qx 'docker run -d --name test-install-web -p 127.0.0.1:8080:80 nginx:stable' "$LOG" || fail "docker run: $(grep '^docker' "$LOG")"
[[ "$(grep -c '^docker run' "$LOG")" == 1 ]] || fail "docker run exactly once"
grep -q '^curl .*http://127.0.0.1:8080/' "$LOG" || fail "curl not run"
grep -qx 'docker rm -f test-install-web' "$LOG" || fail "container not removed"
[[ "$(grep -c '^docker rm -f test-install-web$' "$LOG")" == 1 ]] || fail "a clean pass removes the container once"
[[ "$(grep -c '^k3d cluster delete' "$LOG")" == 1 ]] || fail "a clean pass deletes the cluster once"
[[ "$(last_line)" == 'setup-dev-test-install: PASS' ]] || fail "smoke pass last line: $(last_line)"
# Smoke runs after verify.
[[ "$(grep -nE '^(verify|k3d cluster create)' "$LOG" | head -1)" == *verify* ]] || fail "smoke must follow verify"

# A `$` that would reach sudo -i is refused, not handed to the login shell to expand.
# shellcheck disable=SC2016 # the literal $ is the point
run_case 'SUBSTRATE_NETWORK=net$x' --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "\$ through sudo -i: rc=$rc $(last_line)"; fi
grep -q 'refusing to pass a \$ through sudo -i' <<<"$out" || fail "refusal reason missing: $out"
! grep -q '^k3d' "$LOG" || fail "nothing may run after the refusal"

# The skip hook stays (tests only).
run_case TEST_INSTALL_SKIP_SMOKE=1 --
((rc == 0)) || fail "skip hook: $out"
grep -q 'not checked: smoke (TEST_INSTALL_SKIP_SMOKE)' <<<"$out" || fail "skip-smoke line missing"
! grep -qE '^(k3d|docker|curl)' "$LOG" || fail "skipped smoke must run nothing"

# Network and registry come from substrate.env like docker-substrate's settings.
mkdir -p "$tmp/xdg/setup-dev-linux-wsl"
printf 'SUBSTRATE_NETWORK=custom-net\nSUBSTRATE_REGISTRY=my-reg\nSUBSTRATE_REGISTRY_PORT=5001\n' >"$tmp/xdg/setup-dev-linux-wsl/substrate.env"
run_case --
grep -qx 'k3d cluster create test-install-smoke --network custom-net --wait --timeout 300s --registry-use k3d-my-reg:5001' "$LOG" ||
  fail "substrate.env ignored: $(grep '^k3d' "$LOG")"
run_case SUBSTRATE_NETWORK=env-net --
grep -q -- '--network env-net ' "$LOG" || fail "environment must win over substrate.env: $(grep '^k3d' "$LOG")"
rm -rf "$tmp/xdg"

# Per-call bounds.
grep -q '^curl -fsS --max-time 5 ' "$LOG" || fail "curl must carry --max-time"
# Homebrew is activated in the login shell: without a prefix, k3d is not found and the step fails with the reason.
# The host's own PATH is shadowed without k3d and kubectl, so the case holds on a machine that has them.
clean_path=""
IFS=: read -r -a path_dirs <<<"$PATH"
shadow_n=0
for d in "${path_dirs[@]}"; do
  if [[ -x "$d/k3d" || -x "$d/kubectl" ]]; then
    # The directory also holds ordinary tools (/usr/bin holds bash on a CI runner): shadow it without k3d and kubectl.
    shadow_n=$((shadow_n + 1))
    shadow="$tmp/shadow$shadow_n"
    mkdir -p "$shadow"
    for f in "$d"/*; do
      [[ "${f##*/}" == k3d || "${f##*/}" == kubectl ]] || ln -s "$f" "$shadow/${f##*/}"
    done
    d="$shadow"
  fi
  clean_path+="${clean_path:+:}$d"
done
run_case PATH="$bin:$clean_path" BREW_PREFIX="$tmp/no-such-prefix" --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "missing k3d: rc=$rc $(last_line) $out"; fi
grep -q 'smoke: k3d not found on PATH after activating Homebrew' <<<"$out" || fail "missing-k3d reason: $out"
! grep -q '^docker run' "$LOG" || fail "nothing may start without k3d"

# Node never Ready: FAIL (smoke), both cleanups logged, and no second result line.
run_case FAKE_NODE_NOTREADY=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "node never ready: rc=$rc $(last_line)"; fi
grep -qx 'k3d cluster delete test-install-smoke' "$LOG" || fail "cluster not cleaned after a node failure"
grep -qx 'docker rm -f test-install-web' "$LOG" || fail "container cleanup not attempted after a node failure"
[[ "$(grep -c 'setup-dev-test-install:' <<<"$out")" == 1 ]] || fail "exactly one result line: $out"
! grep -q '^docker run' "$LOG" || fail "the container must not start after the cluster failed"
# k3d create fails: still FAIL (smoke), cleaned.
run_case FAKE_K3D_CREATE_FAIL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "create failure: rc=$rc $(last_line)"; fi
grep -qx 'k3d cluster delete test-install-smoke' "$LOG" || fail "cluster not cleaned after create failure"
# curl never succeeds: FAIL (smoke); the container is removed.
run_case FAKE_CURL_FAIL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "curl failure: rc=$rc $(last_line)"; fi
grep -qx 'docker rm -f test-install-web' "$LOG" || fail "container not removed after curl failure"
# docker run fails.
run_case FAKE_DOCKER_RUN_FAIL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (smoke)' ]]; }; then fail "docker run failure: rc=$rc $(last_line)"; fi

# Kubernetes profile not selected: the k3d half says so, the container half runs.
run_case -- --profiles core,dev,runtime-docker
((rc == 0)) || fail "no kubernetes: rc=$rc $out"
grep -qx 'not checked: k3d cluster (kubernetes profile not selected)' <<<"$out" || fail "k3d not-checked line missing: $out"
! grep -q '^k3d' "$LOG" || fail "k3d must not run without the kubernetes profile"
grep -qx 'docker run -d --name test-install-web -p 127.0.0.1:8080:80 nginx:stable' "$LOG" || fail "container half must still run"
# runtime-docker not selected: the whole step is not checked.
run_case -- --profiles core,dev,kubernetes
((rc == 0)) || fail "no runtime-docker: rc=$rc $out"
grep -qx 'not checked: smoke (runtime-docker not selected)' <<<"$out" || fail "smoke not-checked line missing: $out"
! grep -qE '^(k3d|docker|curl)' "$LOG" || fail "smoke must run nothing without runtime-docker"
[[ "$(last_line)" == 'setup-dev-test-install: PASS' ]] || fail "not-checked pass last line"

# --profiles passes through to both applies.
run_case -- --profiles core,dev
[[ "$(grep -c -- '--profiles core,dev$' "$LOG")" == 2 ]] || fail "--profiles not passed to both: $(grep '^bootstrap ' "$LOG")"
run_case -- --bogus
((rc != 0)) || fail "an unknown option must fail"

# apt locks: a holder that releases after one poll lets bootstrap run; one that never
# releases fails the bootstrap step with bootstrap not run.
echo 0 >"$tmp/polls"
holder="n=\$(cat $tmp/polls); echo \$((n + 1)) >$tmp/polls; ((n < 1))"
run_case "TEST_INSTALL_LOCKS_HELD_CMD=$holder" TEST_INSTALL_LOCK_INTERVAL=0 --
((rc == 0)) || fail "released lock should pass: $out"
[[ "$(cat "$tmp/polls")" == 2 ]] || fail "lock should be polled twice, got $(cat "$tmp/polls")"
((($(bootstrap_count)) == 2)) || fail "bootstrap should run after the lock is released"
run_case TEST_INSTALL_LOCKS_HELD_CMD=true TEST_INSTALL_LOCK_TIMEOUT=1 TEST_INSTALL_LOCK_INTERVAL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "stuck lock: rc=$rc $(last_line)"; fi
grep -q 'apt locks still held after 1s' <<<"$out" || fail "lock reason line missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run while locks are held"

# The periodic apt jobs and the lock wait: stopping comes first; a unit that will not stop
# is a note, never a failure.
# shellcheck disable=SC2016 # the probe expands $FAKE_LOG itself
run_case 'TEST_INSTALL_LOCKS_HELD_CMD=echo lock-probe >>"$FAKE_LOG"; false' FAKE_SYSTEMCTL_FAIL=apt-daily.timer --
((rc == 0)) || fail "a unit that will not stop must not fail the run: rc=$rc $out"
grep -qx 'note: could not stop apt-daily.timer; continuing' <<<"$out" || fail "stop note missing: $out"
grep -qx 'systemctl stop unattended-upgrades.service' "$LOG" || fail "the other units must still be stopped"
[[ "$(grep -nE '^(systemctl stop unattended|lock-probe)' "$LOG" | head -1)" == *systemctl* ]] ||
  fail "the apt jobs must be stopped before the lock wait: $(cat "$LOG")"

# Inside cloud-init's final stage: no wait for cloud-init (it would wait for itself), a
# note instead; the apt jobs are still stopped and the run still passes.
printf '0::/system.slice/cloud-final.service\n' >"$tmp/cgroup-final"
run_case TEST_INSTALL_CGROUP_FILE="$tmp/cgroup-final" FAKE_CLOUDINIT_SLEEP=5 TEST_INSTALL_CLOUDINIT_TIMEOUT=1 --
((rc == 0)) || fail "inside cloud-final: rc=$rc $out"
grep -qx "note: running inside cloud-init's final stage; not waiting for cloud-init" <<<"$out" || fail "cloud-final note missing: $out"
! grep -q '^cloud-init' "$LOG" || fail "cloud-init must not be waited for inside its final stage"
grep -qx 'sudo -n systemctl stop apt-daily.timer' "$LOG" || fail "apt jobs must be stopped inside cloud-final too"

# HOME must be the passwd home that sudo -i will use; anything else, or no passwd entry,
# fails before bootstrap.
run_case FAKE_PASSWD_HOME=/elsewhere --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "HOME mismatch: rc=$rc $(last_line)"; fi
grep -qx "HOME is $HOME, expected /elsewhere" <<<"$out" || fail "HOME reason missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run with the wrong HOME"
run_case FAKE_GETENT_FAIL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "no passwd entry: rc=$rc $(last_line)"; fi
grep -q 'cannot read the passwd entry' <<<"$out" || fail "passwd reason missing: $out"

# Fail closed: no passwordless sudo, no route listing, no free /16, cloud-init stuck, an
# unexpected death.
run_case FAKE_SUDO_FAIL=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "sudo failure: rc=$rc $(last_line)"; fi
grep -q 'passwordless sudo is required in the test machine' <<<"$out" || fail "sudo reason missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run without sudo"
run_case TEST_INSTALL_ROUTES_CMD=false --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "routes failure: rc=$rc $(last_line)"; fi
grep -q 'cannot list IPv4 routes' <<<"$out" || fail "routes reason missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run without a route listing"
run_case "TEST_INSTALL_ROUTES_CMD=printf '172.0.0.0/8 dev eth0\n'" --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "no free /16: rc=$rc $(last_line)"; fi
grep -q 'no free /16' <<<"$out" || fail "no-free-subnet reason missing: $out"
run_case FAKE_CLOUDINIT_SLEEP=5 TEST_INSTALL_CLOUDINIT_TIMEOUT=1 --
if ! { ((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]]; }; then fail "cloud-init timeout: rc=$rc $(last_line)"; fi
grep -q 'cloud-init still running after 1s' <<<"$out" || fail "cloud-init reason missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run while cloud-init runs"
run_case FAKE_SUDO_KILL=1 --
if ! { ((rc != 0)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (internal)' ]]; }; then fail "unexpected death: rc=$rc $(last_line)"; fi

# Subnet clash: the override reaches every step and the note is printed.
run_case "TEST_INSTALL_ROUTES_CMD=printf '172.30.16.0/20 dev eth0\n'" --
((rc == 0)) || fail "clash case failed: $out"
grep -qx 'note: substrate subnet overridden to 172.31.0.0/16 (Default Switch uses 172.30.16.0/20 this boot)' <<<"$out" || fail "note missing: $out"
[[ "$(grep -c '^bootstrap-env SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16$' "$LOG")" == 2 ]] || fail "subnet not in both bootstrap environments"
grep -q '^verify --target linux subnet=172.31.0.0/16$' "$LOG" || fail "subnet not passed to verify"

printf 'test-install: OK\n'
