#!/usr/bin/env bash
# script/test-install and its subnet helpers. Runs the real script in a temporary copy of
# the layout, with a fake bootstrap, script/verify, sudo and cloud-init that log their
# argv and exit with a status chosen by the environment.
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

# --- Pure helpers (common.sh first: it narrows IFS, which the helpers must survive)
# shellcheck source=script/lib/common.sh
source "$ROOT/script/lib/common.sh"
# shellcheck source=script/lib/test-install.sh
source "$LIB"
cidr_overlaps 172.30.16.0/20 172.30.0.0/16 || fail "172.30.16.0/20 should overlap 172.30.0.0/16"
cidr_overlaps 172.30.0.0/16 172.30.16.0/20 || fail "overlap should be symmetric"
cidr_overlaps 172.0.0.0/8 172.31.0.0/16 || fail "a /8 should contain a /16"
refute_command "172.29.0.0/16 must not overlap 172.30.0.0/16" cidr_overlaps 172.29.0.0/16 172.30.0.0/16
refute_command "a malformed CIDR must not overlap" cidr_overlaps nonsense 172.30.0.0/16

assert_eq() {
  [[ "$1" == "$2" ]] || fail "$3: expected '$2', got '$1'"
}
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

# --- The script, against fakes
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
tree="$tmp/repo"
bin="$tmp/bin"
mkdir -p "$tree/script/lib" "$bin"
cp "$SCRIPT" "$tree/script/test-install"
cp "$LIB" "$tree/script/lib/test-install.sh"
cp "$ROOT/script/lib/common.sh" "$tree/script/lib/common.sh"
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
# sudo -n -u USER -i CMD...: log, then run CMD as a login shell stand-in.
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
while [[ "${1:-}" == -* ]]; do
  case "$1" in -u) shift 2 ;; *) shift ;; esac
done
exec "$@"
FAKE
cat >"$bin/cloud-init" <<'FAKE'
#!/usr/bin/env bash
printf 'cloud-init %s\n' "$*" >>"$FAKE_LOG"
FAKE
chmod +x "$tree/bootstrap" "$tree/script/verify" "$tree/script/test-install" "$bin/sudo" "$bin/cloud-init"

marker="$tmp/marker"
touch "$marker"
export TEST_INSTALL_MARKER="$marker"
export TEST_INSTALL_SKIP_SMOKE=1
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
grep -q 'not checked: smoke (TEST_INSTALL_SKIP_SMOKE)' <<<"$out" || fail "skip-smoke line missing"
grep -q '^cloud-init status --wait$' "$LOG" || fail "cloud-init status --wait not called"
[[ "$(grep -n '' "$LOG" | grep -E ':(cloud-init|bootstrap) ' | head -1)" == *cloud-init* ]] || fail "cloud-init must precede bootstrap"
! grep -q 'overridden' <<<"$out" || fail "no note expected without a clash"

# Failures.
run_case FAKE_BOOTSTRAP1=1 --
((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]] || fail "bootstrap failure: rc=$rc $(last_line)"
((($(bootstrap_count)) == 1)) || fail "second apply must not run after a bootstrap failure"
! grep -q '^verify' "$LOG" || fail "verify must not run after a bootstrap failure"
run_case FAKE_BOOTSTRAP2=1 --
((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (second apply)' ]] || fail "second apply failure: rc=$rc $(last_line)"
! grep -q '^verify' "$LOG" || fail "verify must not run after a second-apply failure"
run_case FAKE_VERIFY=1 --
((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (verify)' ]] || fail "verify failure: rc=$rc $(last_line)"

# Without the skip hook, the not-yet-implemented smoke slot says so and passes.
run_case TEST_INSTALL_SKIP_SMOKE= --
grep -q 'not checked: smoke' <<<"$out" || fail "smoke slot message missing"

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
((rc == 1)) && [[ "$(last_line)" == 'setup-dev-test-install: FAIL (bootstrap)' ]] || fail "stuck lock: rc=$rc $(last_line)"
grep -q 'apt locks still held after 1s' <<<"$out" || fail "lock reason line missing: $out"
((($(bootstrap_count)) == 0)) || fail "bootstrap must not run while locks are held"

# Subnet clash: the override reaches every step and the note is printed.
run_case "TEST_INSTALL_ROUTES_CMD=printf '172.30.16.0/20 dev eth0\n'" --
((rc == 0)) || fail "clash case failed: $out"
grep -qx 'note: substrate subnet overridden to 172.31.0.0/16 (Default Switch uses 172.30.16.0/20 this boot)' <<<"$out" || fail "note missing: $out"
[[ "$(grep -c '^bootstrap-env SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16$' "$LOG")" == 2 ]] || fail "subnet not in both bootstrap environments"
grep -q '^verify --target linux subnet=172.31.0.0/16$' "$LOG" || fail "subnet not passed to verify"

printf 'test-install: OK\n'
