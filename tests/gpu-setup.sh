#!/usr/bin/env bash
# script/gpu-setup. Behaviour runs against fakes (sudo, nvidia-ctk, systemctl, docker, id,
# getent) on PATH and a temporary daemon.json, so it needs neither root nor Docker.
# shellcheck disable=SC2016  # the wiring assertions match literal source text
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/gpu-setup"
[[ -x "$SCRIPT" ]] || fail "script/gpu-setup is missing or not executable"

refute_match 'rm |--force|curl|wget|\| *(ba)?sh' "$SCRIPT"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
state="$tmp/state"
mkdir -p "$bin"
LOG="$tmp/fake.log"

# sudo logs, then execs; -n fails when the marker says sudo needs a password.
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
if [[ "${1:-}" == -n ]]; then
  [[ ! -e "$FAKE_STATE/sudo-needs-password" ]] || exit 1
  shift
fi
# docker_group_run's pending form: sudo [-n] -u USER -g docker -- CMD...
if [[ "${1:-}" == -u ]]; then
  [[ ! -e "$FAKE_STATE/sudo-needs-password" ]] || exit 1
  shift 4
  [[ "$1" == -- ]] && shift
fi
exec "$@"
FAKE
cat >"$bin/nvidia-ctk" <<'FAKE'
#!/usr/bin/env bash
printf 'nvidia-ctk %s\n' "$*" >>"$FAKE_LOG"
printf '%s\n' '{"runtimes":{"nvidia":{"path":"nvidia-container-runtime"}}}' >"$GPU_SETUP_DAEMON_JSON"
FAKE
cat >"$bin/systemctl" <<'FAKE'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$FAKE_LOG"
# a restart loads the runtime, as dockerd does from daemon.json
[[ "${1:-}" != restart ]] || echo '{"nvidia":{},"runc":{}}' >"$FAKE_STATE/runtimes"
FAKE
# docker info: prints FAKE_STATE/runtimes; fails when docker-down exists.
cat >"$bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
[[ ! -e "$FAKE_STATE/docker-down" ]] || exit 1
cat "$FAKE_STATE/runtimes"
FAKE
# id -nG: the groups of this process; id -un: alice.
cat >"$bin/id" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  -un) echo alice ;;
  -nG) cat "$FAKE_STATE/groups" 2>/dev/null || echo 'alice docker' ;;
  *) exit 2 ;;
esac
FAKE
cat >"$bin/getent" <<'FAKE'
#!/usr/bin/env bash
printf 'docker:x:999:%s\n' "$(cat "$FAKE_STATE/members" 2>/dev/null)"
FAKE
chmod +x "$bin"/*
# Without nvidia-ctk on PATH: a PATH of the fakes minus it, plus the system tools.
nobin="$tmp/nobin"
mkdir -p "$nobin"
for f in sudo systemctl docker id getent; do ln -s "$bin/$f" "$nobin/$f"; done

fresh() {
  rm -rf "${state:?}"
  mkdir -p "$state"
  : >"$LOG"
  rm -f "$tmp/daemon.json"
  echo '{"runtimes":{"runc":{}}}' >"$state/runtimes"
}
run() {
  local path="$bin:$PATH"
  [[ "${NO_CTK:-0}" != 1 ]] || path="$nobin:$PATH"
  STATUS=0
  OUT="$(
    PATH="$path" FAKE_LOG="$LOG" FAKE_STATE="$state" GPU_SETUP_DAEMON_JSON="$tmp/daemon.json" "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
calls() { grep -c "$1" "$LOG" || true; }
PROF=core,runtime-docker,gpu-nvidia

# Usage errors exit 1 and call nothing.
for args in '' '--bogus' '--check' '--profiles' '--profiles --check'; do
  fresh
  # shellcheck disable=SC2086
  run $args
  [[ "$STATUS" -eq 1 && ! -s "$LOG" ]] || fail "gpu-setup '$args' should exit 1 calling nothing, got $STATUS"
done

# gpu-nvidia not selected: nothing to do, in both modes, no sudo.
for mode in '' --check; do
  fresh
  # shellcheck disable=SC2086
  run --profiles core,runtime-docker $mode
  [[ "$STATUS" -eq 0 && "$OUT" == *'gpu-nvidia not selected, nothing to do.'* && ! -s "$LOG" ]] ||
    fail "not selected ('$mode') must do nothing: $OUT"
done

# gpu-nvidia without runtime-docker is refused (bootstrap refuses first; defence in depth).
fresh
run --profiles core,gpu-nvidia
[[ "$STATUS" -eq 1 && "$OUT" == *runtime-docker* && ! -s "$LOG" ]] || fail "gpu-nvidia without runtime-docker must die: $OUT"

# nvidia-ctk missing: the exact message, in apply and as drift in --check.
fresh
NO_CTK=1 run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'nvidia-ctk is not installed; run ./bootstrap apply (apt-vendor installs it).'* ]] ||
  fail "apply without nvidia-ctk: $OUT"
[[ "$(calls '^sudo ')" -eq 0 ]] || fail "apply without nvidia-ctk must not call sudo"
NO_CTK=1 run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'drift: nvidia-ctk is not installed'* ]] || fail "--check without nvidia-ctk: $OUT"

# Apply on a fresh file: configure, then exactly one restart.
fresh
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "apply failed: $OUT"
grep -qx 'sudo nvidia-ctk runtime configure --runtime=docker' "$LOG" || fail "configure not run via sudo: $(cat "$LOG")"
[[ "$(calls '^systemctl restart docker')" -eq 1 ]] || fail "expected exactly one restart: $(cat "$LOG")"
[[ "$(grep -n 'nvidia-ctk runtime' "$LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n 'systemctl restart' "$LOG" | head -1 | cut -d: -f1)" ]] ||
  fail "restart must follow configure"
grep -qx 'sudo systemctl restart docker' "$LOG" || fail "restart must be via sudo"

# Apply again: configure runs (it is idempotent) but nothing changes, so no restart.
: >"$LOG"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$OUT" == *"Docker's nvidia runtime is already configured."* ]] || fail "second apply: $OUT"
[[ "$(calls 'systemctl ')" -eq 0 ]] || fail "second apply must not restart docker: $(cat "$LOG")"

# daemon.json already configured but the running Docker lacks the runtime (an earlier
# restart failed): exactly one restart, then it is reported configured.
fresh
echo '{"runtimes":{"nvidia":{"path":"nvidia-container-runtime"}}}' >"$tmp/daemon.json"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(calls '^systemctl restart docker')" -eq 1 ]] || fail "configured file, no runtime: expected one restart: $OUT $(cat "$LOG")"
: >"$LOG"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(calls 'systemctl ')" -eq 0 && "$OUT" == *'already configured'* ]] || fail "configured and loaded: no restart: $OUT"

# An unreadable daemon.json (here a directory) dies and restarts nothing.
fresh
mkdir "$tmp/daemon.json"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'cannot read'* && "$(calls 'systemctl ')" -eq 0 ]] || fail "unreadable daemon.json must die: $OUT"
rmdir "$tmp/daemon.json"

# --check with the runtime listed passes, and never calls sudo (group active).
fresh
echo '{"nvidia":{"path":"nvidia-container-runtime"},"runc":{}}' >"$state/runtimes"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* && "$(calls '^sudo ')" -eq 0 ]] || fail "--check with runtime: $OUT"
grep -qx "docker info --format {{json .Runtimes}}" "$LOG" || fail "--check must ask docker info for the runtimes: $(cat "$LOG")"

# --check without the runtime: drift, exit 1, no sudo.
fresh
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *'drift: Docker has no nvidia runtime; run ./bootstrap apply'* ]] || fail "--check without runtime: $OUT"
[[ "$(calls '^sudo ')" -eq 0 ]] || fail "--check without runtime must not call sudo"

# Pending group, sudo -n works: the runtime is read through `sudo -n -u alice -g docker`.
fresh
echo '{"nvidia":{}}' >"$state/runtimes"
echo wheel >"$state/groups"
echo alice >"$state/members"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" != *drift* ]] || fail "pending group, sudo -n ok: $OUT"
grep -qx 'sudo -n -u alice -g docker -- docker info --format {{json .Runtimes}}' "$LOG" || fail "expected the sudo -n pending form: $(cat "$LOG")"
[[ "$(grep -c '^sudo ' "$LOG")" -eq 1 ]] || fail "only the sudo -n form may run: $(cat "$LOG")"

# Pending group and sudo needs a password: not checked, exit 0, nothing prompted.
fresh
echo wheel >"$state/groups"
echo alice >"$state/members"
touch "$state/sudo-needs-password"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 && "$OUT" == *"not checked: Docker's runtimes (the docker group is not active in this session; open a new terminal)"* ]] ||
  fail "pending + password: $OUT"
[[ "$OUT" != *drift* ]] || fail "pending + password must not report drift"
grep -q '^sudo [^-]' "$LOG" && fail "--check must only use sudo -n: $(cat "$LOG")"

# Active group but the daemon is down: drift, not 'not checked'.
fresh
touch "$state/docker-down"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 1 && "$OUT" == *drift* ]] || fail "daemon down must be drift: $OUT"

# Never as root: EUID is readonly, so assert statically that the guard sits after the
# --check branch and before the first sudo call.
guard="$(grep -n '^require_not_root$' "$SCRIPT" | cut -d: -f1)"
# shellcheck disable=SC2016  # a literal source line, not an expansion
checkend="$(grep -n -F '  exit 1' "$SCRIPT" | tail -1 | cut -d: -f1)"
firstsudo="$(grep -n 'sudo ' "$SCRIPT" | grep -v -e '^[0-9]*:#' -e 'echo' -e 'log ' -e '^[0-9]*:  *#' -e '    if \[\[' | head -n1 | cut -d: -f1)"
[[ -n "$guard" && -n "$checkend" && -n "$firstsudo" && "$checkend" -lt "$guard" && "$guard" -lt "$firstsudo" ]] ||
  fail "require_not_root must follow the --check branch and precede the first sudo call ($checkend $guard $firstsudo)"

# Wiring: bootstrap runs the step directly after Docker Engine; verify gates the check on gpu-nvidia.
b="$ROOT/bootstrap"
engine="$(grep -n '^run_step "Docker Engine"' "$b" | cut -d: -f1)"
[[ -n "$engine" && "$(sed -n "$((engine + 2))p" "$b")" == 'run_step "GPU containers" "$ROOT/script/gpu-setup" --profiles "$profiles"' ]] ||
  fail "bootstrap must run 'GPU containers' directly after (a comment may sit between) Docker Engine"
assert_match 'docker setup, gpu containers, install-homebrew' "$b"
v="$ROOT/script/verify"
assert_match '== \*,gpu-nvidia,\* \]\]; then' "$v"
assert_match 'check "GPU containers \(nvidia runtime\)" "\$ROOT/script/gpu-setup" --profiles "\$profiles" --check' "$v"
assert_match '^  gpu-setup$' "$ROOT/script/test"

echo 'gpu-setup tests passed.'
