#!/usr/bin/env bash
# script/docker-substrate and the docker-group helpers in script/lib/common.sh. Behaviour
# runs against fakes (docker, k3d, ip, id, getent, sudo) on PATH that keep their state in
# files under a temporary directory and log every call, so it needs neither Docker, k3d,
# root nor Linux.
# shellcheck disable=SC2030,SC2031 # the helpers deliberately set state inside subshells
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/docker-substrate"
[[ -x "$SCRIPT" ]] || fail "script/docker-substrate is missing or not executable"

unset SUBSTRATE_NETWORK SUBSTRATE_NETWORK_SUBNET SUBSTRATE_REGISTRY SUBSTRATE_REGISTRY_HOST \
  SUBSTRATE_REGISTRY_PORT SUBSTRATE_BUILDER DOCKER_GROUP_NONINTERACTIVE

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
mkdir -p "$bin"
# The settings file lives under XDG_CONFIG_HOME: a temporary one, so the operator's own
# file is never read. Only the (f2) cases write it.
export XDG_CONFIG_HOME="$tmp/xdg"
SETTINGS_DIR="$XDG_CONFIG_HOME/setup-dev-linux-wsl"
SETTINGS="$SETTINGS_DIR/substrate.env"

# docker: networks/<name> holds the subnet; containers/<name>/{running,hostip,port};
# builders/<name> exists. -f/--format and --type are taken out before dispatch.
cat >"$bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
S="$FAKE_STATE"
mkdir -p "$S/networks" "$S/containers" "$S/builders"
fmt="" args=()
while (($#)); do
  case "$1" in
    -f | --format | --type)
      [[ "$1" == --type ]] || fmt="$2"
      shift 2
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done
set -- "${args[@]}"
case "$1" in
  info) exit 0 ;;
  network)
    case "$2" in
      inspect)
        [[ -f "$S/networks/$3" ]] || exit 1
        [[ -z "$fmt" ]] || cat "$S/networks/$3"
        ;;
      create) printf '%s\n' "$4" >"$S/networks/$5" ;; # create --subnet CIDR NAME
      *) exit 2 ;;
    esac
    ;;
  ps) ls "$S/containers" ;;
  inspect)
    c="$S/containers/$2"
    [[ -d "$c" ]] || exit 1
    case "$fmt" in
      *PortBindings*) # one binding per line of hostip
        sep="" json=""
        while IFS= read -r h; do
          json+="$sep{\"HostIp\":\"$h\",\"HostPort\":\"$(cat "$c/port")\"}"
          sep=,
        done <"$c/hostip"
        printf '{"5000/tcp":[%s]}\n' "$json"
        ;;
      *State.Running*) cat "$c/running" ;;
      *) printf '[{}]\n' ;;
    esac
    ;;
  start)
    [[ -d "$S/containers/$2" ]] || exit 1
    printf 'true\n' >"$S/containers/$2/running"
    ;;
  buildx)
    case "$2" in
      inspect) [[ -e "$S/builders/$3" ]] ;;
      create) touch "$S/builders/$4" ;; # create --name NAME ...
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
# k3d registry create NAME --port HOST:PORT: a running container k3d-NAME on HOST:PORT.
cat >"$bin/k3d" <<'FAKE'
#!/usr/bin/env bash
printf 'k3d %s\n' "$*" >>"$FAKE_LOG"
[[ "$1 $2" == 'registry create' ]] || exit 2
name="$3" port=""
shift 3
while (($#)); do
  [[ "$1" != --port ]] || port="${2:-}"
  shift
done
c="$FAKE_STATE/containers/k3d-$name"
mkdir -p "$c"
printf '%s\n' "${port%:*}" >"$c/hostip"
printf '%s\n' "${port##*:}" >"$c/port"
printf 'true\n' >"$c/running"
FAKE
cat >"$bin/ip" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == '-4 route show' ]] || exit 2
[[ -z "${FAKE_ROUTES:-}" ]] || printf '%s\n' "$FAKE_ROUTES"
FAKE
cat >"$bin/id" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  -nG) printf '%s\n' "$FAKE_GROUPS" ;;
  -un) printf 'alice\n' ;;
  *) exit 2 ;;
esac
FAKE
cat >"$bin/getent" <<'FAKE'
#!/usr/bin/env bash
[[ "$1 $2" == 'group docker' ]] || exit 2
printf 'docker:x:999:%s\n' "${FAKE_MEMBERS:-}"
FAKE
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
while (($#)); do
  case "$1" in
    -n) shift ;;
    -u | -g) shift 2 ;;
    --)
      shift
      break
      ;;
    *) break ;;
  esac
done
exec "$@"
FAKE
chmod +x "$bin"/*

LOG="$tmp/fake.log"
STATE="$tmp/state"
BASE_ROUTES='default via 172.22.176.1 dev eth0 proto kernel
172.22.176.0/20 dev eth0 proto kernel scope link src 172.22.180.5
172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1 linkdown'
fresh() {
  rm -rf "$STATE"
  mkdir -p "$STATE/networks" "$STATE/containers" "$STATE/builders"
  : >"$LOG"
  T_GROUPS='alice sudo docker'
  T_MEMBERS='alice'
  T_ROUTES="$BASE_ROUTES"
}
PATH_RUN="$bin:$PATH"
run() {
  STATUS=0
  OUT="$(
    PATH="$PATH_RUN" FAKE_LOG="$LOG" FAKE_STATE="$STATE" FAKE_GROUPS="$T_GROUPS" \
      FAKE_MEMBERS="$T_MEMBERS" FAKE_ROUTES="$T_ROUTES" "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
# run_with VAR=VALUE... [--] ARGS...: run, with extra variables in the script's environment.
run_with() {
  local -a vars=()
  while [[ $# -gt 0 && "$1" == *=* ]]; do
    vars+=("$1")
    shift
  done
  [[ "${1:-}" != -- ]] || shift
  STATUS=0
  OUT="$(
    env "${vars[@]}" PATH="$PATH_RUN" FAKE_LOG="$LOG" FAKE_STATE="$STATE" FAKE_GROUPS="$T_GROUPS" \
      FAKE_MEMBERS="$T_MEMBERS" FAKE_ROUTES="$T_ROUTES" "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
# add_container NAME HOSTIP RUNNING
add_container() {
  mkdir -p "$STATE/containers/$1"
  printf '%s\n' "$2" >"$STATE/containers/$1/hostip"
  printf '5000\n' >"$STATE/containers/$1/port"
  printf '%s\n' "$3" >"$STATE/containers/$1/running"
}
# A complete, correct substrate.
complete_state() {
  printf '172.30.0.0/16\n' >"$STATE/networks/k3d-lan"
  add_container k3d-shared-registry 127.0.0.1 true
  touch "$STATE/builders/dev"
}
PROF=core,runtime-docker,kubernetes

# Usage errors exit 1 and call nothing.
for args in '' '--bogus' '--profiles' '--profiles --verify' '--verify'; do
  fresh
  # shellcheck disable=SC2086  # deliberate split of the argument string
  run $args
  [[ "$STATUS" -eq 1 && ! -s "$LOG" ]] || fail "docker-substrate '$args' should exit 1 calling nothing, got $STATUS: $OUT"
done

# (a) Empty state, group active: all three objects created as declared.
fresh
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "(a) apply failed ($STATUS): $OUT"
[[ "$(cat "$STATE/networks/k3d-lan")" == 172.30.0.0/16 ]] || fail "(a) network k3d-lan not on 172.30.0.0/16"
[[ "$(cat "$STATE/containers/k3d-shared-registry/hostip")" == 127.0.0.1 ]] || fail "(a) registry not on 127.0.0.1"
[[ "$(cat "$STATE/containers/k3d-shared-registry/port")" == 5000 ]] || fail "(a) registry not on port 5000"
[[ -e "$STATE/builders/dev" ]] || fail "(a) builder dev not created"
grep -q -- '--driver docker-container --bootstrap' "$LOG" || fail "(a) builder flags: $(cat "$LOG")"
for text in 'Substrate ready.' 'network: k3d-lan' '- k3d-shared-registry:5000' '127.0.0.1:8080:80'; do
  [[ "$OUT" == *"$text"* ]] || fail "(a) output lacks '$text': $OUT"
done
refute_match '^sudo ' "$LOG"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 0 && "$OUT" == *'Substrate matches the declared state.'* ]] || fail "(a) --verify after apply: $OUT"
run --profiles "$PROF" --check
[[ "$STATUS" -eq 0 ]] || fail "(a) --check after apply: $OUT"
run --profiles "$PROF" --status
[[ "$STATUS" -eq 0 && "$OUT" == *'172.30.0.0/16'* && "$OUT" == *'127.0.0.1:5000'* && "$OUT" == *'builder dev'* ]] ||
  fail "(a) --status: $OUT"

# (b) A second apply creates nothing.
: >"$LOG"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$OUT" == *'Substrate ready.'* ]] || fail "(b) second apply: $OUT"
refute_match 'create' "$LOG"

# (c) Wrong subnet: reported with the fix, never removed; the rest is still built.
fresh
printf '10.9.0.0/16\n' >"$STATE/networks/k3d-lan"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'docker network rm k3d-lan'* && "$OUT" != *'Substrate ready.'* ]] ||
  fail "(c) wrong subnet should exit 1 with the fix: $STATUS $OUT"
refute_match 'network rm' "$LOG"
[[ "$(cat "$STATE/networks/k3d-lan")" == 10.9.0.0/16 ]] || fail "(c) the network was changed"
[[ -e "$STATE/builders/dev" && -d "$STATE/containers/k3d-shared-registry" ]] || fail "(c) the other objects should still be built"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 1 && "$OUT" == *'10.9.0.0/16'* ]] || fail "(c) --verify should flag the subnet: $OUT"

# (d) Registry off loopback: reported with the fix, never removed or started.
fresh
printf '172.30.0.0/16\n' >"$STATE/networks/k3d-lan"
touch "$STATE/builders/dev"
add_container k3d-shared-registry 0.0.0.0 false
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'k3d registry delete shared-registry'* ]] || fail "(d) off-loopback registry: $STATUS $OUT"
refute_match 'delete|docker rm|docker start' "$LOG"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 1 && "$OUT" == *'not published on 127.0.0.1'* ]] || fail "(d) --verify should flag loopback: $OUT"
# One binding on loopback beside one on every interface is still off loopback.
fresh
printf '172.30.0.0/16\n' >"$STATE/networks/k3d-lan"
touch "$STATE/builders/dev"
add_container k3d-shared-registry 127.0.0.1 true
printf '0.0.0.0\n' >>"$STATE/containers/k3d-shared-registry/hostip"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 1 && "$OUT" == *'not published on 127.0.0.1'* ]] || fail "(d) a mixed binding should fail --verify: $OUT"
# A registry under the bare name was not made by k3d: the fix is docker rm -f.
fresh
printf '172.30.0.0/16\n' >"$STATE/networks/k3d-lan"
touch "$STATE/builders/dev"
add_container shared-registry 0.0.0.0 true
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'docker rm -f shared-registry'* ]] || fail "(d) bare-name registry fix: $STATUS $OUT"
refute_match 'delete|docker rm|registry create' "$LOG"

# (e) Registry stopped: --verify fails with "stopped", apply starts it.
fresh
complete_state
printf 'false\n' >"$STATE/containers/k3d-shared-registry/running"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 1 && "$OUT" == *stopped* ]] || fail "(e) --verify should flag a stopped registry: $OUT"
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "(e) apply failed: $OUT"
grep -qx 'docker start k3d-shared-registry' "$LOG" || fail "(e) the registry was not started: $(cat "$LOG")"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 0 ]] || fail "(e) --verify after start: $OUT"

# (f) A route inside the subnet stops apply before any network is created.
fresh
T_ROUTES="$BASE_ROUTES
172.30.5.0/24 dev eth1 proto kernel scope link src 172.30.5.2"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'overlaps 172.30.0.0/16'* && "$OUT" == *'SUBSTRATE_NETWORK_SUBNET='* ]] ||
  fail "(f) a clashing route should stop apply: $STATUS $OUT"
refute_match 'network create' "$LOG"
# The message says how to persist the choice: the two commands, exactly.
[[ "$OUT" == *"  mkdir -p $SETTINGS_DIR && printf 'SUBSTRATE_NETWORK_SUBNET=%s\n' '<cidr>' >> $SETTINGS"* ]] ||
  fail "(f) the clash message must print the persist command: $OUT"
[[ "$OUT" == *"  ./script/docker-substrate --profiles $PROF"* ]] || fail "(f) the clash message must print the re-run: $OUT"
# The override picks a free subnet.
STATUS=0
OUT="$(SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16 PATH="$PATH_RUN" FAKE_LOG="$LOG" FAKE_STATE="$STATE" \
  FAKE_GROUPS="$T_GROUPS" FAKE_MEMBERS="$T_MEMBERS" FAKE_ROUTES="$T_ROUTES" "$SCRIPT" --profiles "$PROF" 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 && "$(cat "$STATE/networks/k3d-lan")" == 172.31.0.0/16 ]] || fail "(f) the subnet override: $STATUS $OUT"
# A failing ip is a stop, not "no clash".
printf '#!/usr/bin/env bash\nexit 1\n' >"$tmp/ipfail"
fresh
mkdir -p "$tmp/ipbin"
cp "$tmp/ipfail" "$tmp/ipbin/ip"
chmod +x "$tmp/ipbin/ip"
PATH_RUN="$tmp/ipbin:$bin:$PATH"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'ip -4 route show failed'* ]] || fail "(f) a failing ip must stop apply: $STATUS $OUT"
refute_match 'network create' "$LOG"
PATH_RUN="$bin:$PATH"
# A blackhole route counts; the default route never does.
fresh
T_ROUTES="$BASE_ROUTES
blackhole 172.30.9.0/24"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'overlaps 172.30.0.0/16'* ]] || fail "(f) a blackhole route should clash: $OUT"

# (f2) The settings file persists an override, so the later runs that pass no variable
# (bootstrap, verify) keep using it. It is parsed, never sourced.
mkdir -p "$SETTINGS_DIR"
settings() { # settings LINE...: write the settings file, mode 0600
  printf '%s\n' "$@" >"$SETTINGS"
  chmod 600 "$SETTINGS"
}
# A value from the file is used; comments and blank lines are fine.
fresh
settings '# chosen after a VPN clash' '' 'SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16'
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(cat "$STATE/networks/k3d-lan")" == 172.31.0.0/16 ]] || fail "(f2) the file's subnet: $STATUS $OUT"
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 0 ]] || fail "(f2) --verify with no variable must use the file: $OUT"
run --profiles "$PROF" --dry-run
[[ "$OUT" == *'docker network create --subnet 172.31.0.0/16 k3d-lan'* ]] || fail "(f2) --dry-run must use the file: $OUT"
# A later line wins, as appending with >> expects.
settings 'SUBSTRATE_BUILDER=one' 'SUBSTRATE_BUILDER=two'
run --profiles "$PROF" --dry-run
[[ "$OUT" == *'docker buildx create --name two '* ]] || fail "(f2) the later line must win: $OUT"
# The caller's environment wins over the file.
fresh
settings 'SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16'
run_with SUBSTRATE_NETWORK_SUBNET=172.29.0.0/16 -- --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(cat "$STATE/networks/k3d-lan")" == 172.29.0.0/16 ]] || fail "(f2) env must win over the file: $STATUS $OUT"
# A value from the file is validated like one from the environment.
fresh
settings 'SUBSTRATE_NETWORK_SUBNET=172.31.0.0'
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'not an IPv4 CIDR'* && ! -s "$LOG" ]] || fail "(f2) a bad subnet in the file: $STATUS $OUT"
# Fail closed, naming the file and line, before any call: an unknown key, a bad value, a
# line that is not NAME=value. A command substitution is never run.
# shellcheck disable=SC2016 # the $(...) is the file's literal text, never expanded
for bad in 'SUBSTRATE_COLOUR=blue' 'SUBSTRATE_NETWORK=k3d lan' 'SUBSTRATE_NETWORK=$(touch '"$tmp/pwned"')' \
  'export SUBSTRATE_NETWORK=k3d-lan' 'SUBSTRATE_NETWORK=' ' SUBSTRATE_NETWORK=k3d-lan'; do
  fresh
  settings '# ok' 'SUBSTRATE_REGISTRY_PORT=5000' "$bad"
  run --profiles "$PROF" --verify
  [[ "$STATUS" -eq 1 && "$OUT" == *"$SETTINGS line 3"* && ! -s "$LOG" ]] ||
    fail "(f2) '$bad' must fail closed naming line 3: $STATUS $OUT"
done
[[ ! -e "$tmp/pwned" ]] || fail "(f2) the settings file was sourced"
# Fail closed on a group- or world-writable file and on a symlink.
for mode in 620 602 660; do
  fresh
  settings 'SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16'
  chmod "$mode" "$SETTINGS"
  run --profiles "$PROF" --status
  [[ "$STATUS" -eq 1 && "$OUT" == *'group- or world-writable'* && ! -s "$LOG" ]] ||
    fail "(f2) a mode $mode settings file must fail closed: $STATUS $OUT"
done
fresh
settings 'SUBSTRATE_NETWORK_SUBNET=172.31.0.0/16'
mv "$SETTINGS" "$tmp/real.env"
ln -s "$tmp/real.env" "$SETTINGS"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'not a regular file'* && ! -s "$LOG" ]] || fail "(f2) a symlinked settings file: $STATUS $OUT"
rm -f "$SETTINGS" "$tmp/real.env"
mkdir "$SETTINGS"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'not a regular file'* ]] || fail "(f2) a directory as settings file: $STATUS $OUT"
rmdir "$SETTINGS"
# An absent file is fine (every case above and below runs without one).
fresh
run --profiles "$PROF"
[[ "$STATUS" -eq 0 && "$(cat "$STATE/networks/k3d-lan")" == 172.30.0.0/16 ]] || fail "(f2) no settings file: $STATUS $OUT"

# (g) Group pending: every docker and k3d call goes through sudo -u alice -g docker.
fresh
T_GROUPS='alice sudo'
run --profiles "$PROF"
[[ "$STATUS" -eq 0 ]] || fail "(g) pending apply failed: $OUT"
[[ "$(grep -c 'Using sudo -g docker: your docker group membership takes effect in the next session.' <<<"$OUT")" -eq 1 ]] ||
  fail "(g) the pending note should appear exactly once: $OUT"
grep -qE '^sudo -u alice -g docker -- /.*/docker network create' "$LOG" || fail "(g) network create not via sudo -g: $(cat "$LOG")"
grep -qE '^sudo -u alice -g docker -- /.*/k3d registry create' "$LOG" || fail "(g) k3d not via sudo -g: $(cat "$LOG")"
grep -qE '^sudo -u alice -g docker -- /.*/docker buildx create' "$LOG" || fail "(g) buildx not via sudo -g: $(cat "$LOG")"
[[ -z "$(grep '^sudo ' "$LOG" | grep -v '^sudo -u alice -g docker -- ' || true)" ]] ||
  fail "(g) a sudo call not as alice with group docker: $(cat "$LOG")"
[[ "$(grep -c '^docker ' "$LOG")" -eq "$(grep -cE '^sudo .*/docker ' "$LOG")" ]] ||
  fail "(g) a docker call bypassed sudo -g docker: $(cat "$LOG")"

# (g2) The same, non-interactive: sudo -n so nothing can prompt.
fresh
T_GROUPS='alice sudo'
STATUS=0
OUT="$(DOCKER_GROUP_NONINTERACTIVE=1 PATH="$PATH_RUN" FAKE_LOG="$LOG" FAKE_STATE="$STATE" FAKE_GROUPS="$T_GROUPS" \
  FAKE_MEMBERS="$T_MEMBERS" FAKE_ROUTES="$T_ROUTES" "$SCRIPT" --profiles "$PROF" 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 ]] || fail "(g2) non-interactive pending apply failed: $OUT"
grep -q '^sudo ' "$LOG" || fail "(g2) no sudo calls: $(cat "$LOG")"
[[ -z "$(grep '^sudo ' "$LOG" | grep -v '^sudo -n -u alice -g docker -- ' || true)" ]] ||
  fail "(g2) every sudo call must carry -n: $(cat "$LOG")"

# (g3) The read-only modes default to sudo -n, so `./bootstrap plan` (which runs --check
# without the variable) never prompts; a caller's explicit 0 is kept. Apply is (g).
for mode in --verify --check --status; do
  fresh
  complete_state
  T_GROUPS='alice sudo'
  run --profiles "$PROF" "$mode"
  [[ "$STATUS" -eq 0 ]] || fail "(g3) pending $mode failed: $OUT"
  grep -q '^sudo ' "$LOG" || fail "(g3) $mode made no sudo call: $(cat "$LOG")"
  [[ -z "$(grep '^sudo ' "$LOG" | grep -v '^sudo -n -u alice -g docker -- ' || true)" ]] ||
    fail "(g3) $mode must default to sudo -n: $(cat "$LOG")"
done
fresh
complete_state
T_GROUPS='alice sudo'
run_with DOCKER_GROUP_NONINTERACTIVE=0 -- --profiles "$PROF" --verify
[[ "$STATUS" -eq 0 && -z "$(grep '^sudo -n ' "$LOG" || true)" ]] ||
  fail "(g3) an explicit DOCKER_GROUP_NONINTERACTIVE=0 must be kept: $(cat "$LOG")"

# (h) Group absent: exit 1 naming the user, no docker call.
fresh
T_GROUPS='alice sudo'
T_MEMBERS='bob'
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'alice is not in the docker group'* ]] || fail "(h) absent group: $STATUS $OUT"
refute_match '^(docker|k3d|sudo) ' "$LOG"

# (i) runtime-docker not selected: nothing to do, in every mode.
for mode in '' --verify --check --status --dry-run; do
  fresh
  # shellcheck disable=SC2086
  run --profiles core,dev $mode
  [[ "$STATUS" -eq 0 && "$OUT" == *'nothing to do'* && ! -s "$LOG" ]] || fail "(i) '$mode' should do nothing: $OUT"
done

# (j) No kubernetes profile: network and builder only, k3d never called.
fresh
run --profiles core,runtime-docker
[[ "$STATUS" -eq 0 && "$OUT" == *'Registry skipped'* ]] || fail "(j) apply without kubernetes: $STATUS $OUT"
[[ -f "$STATE/networks/k3d-lan" && -e "$STATE/builders/dev" ]] || fail "(j) network and builder should be created"
refute_match '^k3d |registry' "$LOG"
run --profiles core,runtime-docker --verify
[[ "$STATUS" -eq 0 && "$OUT" == *'Registry skipped'* ]] || fail "(j) --verify without kubernetes: $OUT"

# k3d missing with kubernetes selected: apply and verify fail, apply before any change.
nobin="$tmp/nobin"
mkdir -p "$nobin"
for t in "$bin"/*; do [[ "${t##*/}" == k3d ]] || ln -sf "$t" "$nobin/"; done
for t in bash env cat grep cut dirname mkdir ls touch; do
  p="$(command -v "$t" 2>/dev/null || true)"
  [[ -z "$p" || "$p" != /* ]] || ln -sf "$p" "$nobin/$t"
done
fresh
PATH_RUN="$nobin"
run --profiles "$PROF"
[[ "$STATUS" -eq 1 && "$OUT" == *'k3d not found; run ./bootstrap apply (Homebrew packages).'* ]] || fail "k3d missing, apply: $STATUS $OUT"
[[ ! -s "$LOG" ]] || fail "k3d missing: apply must change nothing: $(cat "$LOG")"
complete_state
run --profiles "$PROF" --verify
[[ "$STATUS" -eq 1 && "$OUT" == *'k3d not found'* ]] || fail "k3d missing, verify: $STATUS $OUT"
PATH_RUN="$bin:$PATH"

# (k) --dry-run prints the three commands and calls nothing.
fresh
run --profiles "$PROF" --dry-run
[[ "$STATUS" -eq 0 && ! -s "$LOG" ]] || fail "(k) --dry-run called something: $(cat "$LOG")"
for text in 'docker network create --subnet 172.30.0.0/16 k3d-lan' 'k3d registry create shared-registry --port 127.0.0.1:5000' \
  'docker buildx create --name dev --driver docker-container --bootstrap'; do
  [[ "$OUT" == *"$text"* ]] || fail "(k) --dry-run lacks '$text': $OUT"
done

# (l) Nothing is deleted automatically: the removal commands appear only inside messages.
# A removal is any way the script could reach docker or k3d (plain, through docker_cmd,
# k3d_cmd or docker_group_run, or as "$DOCKER"/"$K3D") followed by an optional object
# (network, container, buildx, image, volume, registry, system) and rm, rmi, delete,
# remove or prune.
REMOVAL='(docker|k3d|docker_cmd|k3d_cmd|docker_group_run|"?[$][{]?(DOCKER|K3D)[}]?"?)( +[a-z]+)? +(rm|rmi|delete|remove|prune)([ "]|$)'
# removal_lines FILE: the numbered lines of FILE that remove something outside a comment
# or a message.
removal_lines() {
  grep -nE "$REMOVAL" "$1" | grep -vE '^[0-9]+: *#' |
    grep -vE '(^|[^a-z_])(log|warn|die|printf|echo) ' || true
}
# Self-check: every spelling is caught, a message line and a comment are not.
bad="$tmp/removal-spellings"
cat >"$bad" <<'BAD'
  docker rm -f shared-registry
  docker network rm k3d-lan
  docker container rm shared-registry
  docker buildx rm dev
  docker image rm registry:2
  docker rmi registry:2
  docker volume rm cache
  docker system prune -f
  k3d registry delete shared-registry
  docker_cmd rm -f "$name"
  docker_cmd network rm "$NETWORK"
  docker_cmd container rm "$name"
  docker_cmd buildx rm "$BUILDER"
  k3d_cmd registry delete "$REGISTRY"
  "$DOCKER" rm x
  "$DOCKER" network rm x
  ${DOCKER} rmi x
  $DOCKER volume rm x
  "$K3D" registry delete x
  docker_group_run "$DOCKER" image rm x
BAD
spellings="$(grep -c . "$bad")"
caught="$(removal_lines "$bad" | grep -c . || true)"
[[ "$caught" -eq "$spellings" ]] ||
  fail "(l) the removal guard caught $caught of $spellings spellings: $(removal_lines "$bad")"
cat >"$bad" <<'GOOD'
      warn "  docker network rm $NETWORK && $(rerun)"
        log "  k3d registry delete $REGISTRY"
# docker_cmd rm is never run
GOOD
[[ -z "$(removal_lines "$bad")" ]] || fail "(l) the removal guard flags a message or comment: $(removal_lines "$bad")"
# The script itself.
[[ -z "$(removal_lines "$SCRIPT")" ]] || fail "(l) docker-substrate removes something: $(removal_lines "$SCRIPT")"

# (m) cidr_overlap, from the script sourced without running it.
overlap() { (
  # shellcheck source=/dev/null
  source "$SCRIPT"
  cidr_overlap "$1" "$2"
); }
overlap 172.30.0.0/16 172.30.255.0/24 || fail "(m) 172.30.0.0/16 and 172.30.255.0/24 overlap"
! overlap 172.30.0.0/16 172.31.0.0/16 || fail "(m) 172.30.0.0/16 and 172.31.0.0/16 do not overlap"
overlap 172.30.0.0/16 0.0.0.0/0 || fail "(m) 0.0.0.0/0 overlaps everything"
overlap 10.255.0.0/16 10.0.0.0/8 || fail "(m) 10.0.0.0/8 contains 10.255.0.0/16"
! overlap 192.168.1.0/24 192.168.2.0/24 || fail "(m) adjacent /24s do not overlap"
overlap 172.30.0.0/16 172.30.7.9 || fail "(m) a bare address is a /32"
! overlap 172.30.0.0/16 172.29.255.255 || fail "(m) 172.29.255.255 is outside 172.30.0.0/16"

# docker_group_state, from common.sh: active, pending, absent.
state() { (
  PATH="$bin:$PATH" FAKE_GROUPS="$1" FAKE_MEMBERS="$2"
  export PATH FAKE_GROUPS FAKE_MEMBERS
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  docker_group_state "${3:-}"
); }
[[ "$(state 'alice docker' '')" == active ]] || fail "docker_group_state: active"
[[ "$(state 'alice sudo' 'bob,alice')" == pending ]] || fail "docker_group_state: pending"
[[ "$(state 'alice sudo' 'bob')" == absent ]] || fail "docker_group_state: absent"
[[ "$(state 'alice sudo' 'alicex')" == absent ]] || fail "docker_group_state: a prefix is not membership"
[[ "$(state 'alice sudo' 'bob' bob)" == pending ]] || fail "docker_group_state: explicit USER"

# --- verify wiring.
V="$ROOT/script/verify"
assert_match 'check "Docker usable as ' "$V"
assert_match 'check "container substrate"' "$V"
assert_match 'check "single container runtime" single_container_runtime' "$V"
# shellcheck disable=SC2016 # literal text of verify, not an expansion
assert_match 'docker_substrate_verify "\$ROOT/script/docker-substrate" "\$profiles"' "$V"
assert_match '^export DOCKER_GROUP_NONINTERACTIVE=1' "$V"
assert_match 'runtime-docker' "$V"
# shellcheck disable=SC2016 # literal text of verify, not an expansion
assert_match '\[\[ "\$target" == wsl \]\]' "$V"

# verify's check(): a pass hides the command's output, except the `not checked:` and
# `note:` lines, which are shown indented under the [OK] line so a check that was not
# made never reads as plain green.
check_fn="$(sed -n '/^check() {/,/^}/p' "$V")"
[[ -n "$check_fn" ]] || fail "verify has no check() function"
vcheck() { ( # vcheck LABEL COMMAND...: run verify's check() and print what it shows
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  # shellcheck disable=SC2034 # read by the eval-ed check()
  failures=0
  eval "$check_fn"
  check "$@" 2>&1
); }
out="$(vcheck "Docker usable" printf 'pending; next session\nnot checked: needs sudo (run verify from a new session)\n')"
[[ "$out" == *"[OK]"*"Docker usable"$'\n'"    not checked: needs sudo (run verify from a new session)" ]] ||
  fail "check() must show a passing check's not-checked line under [OK]: $out"
[[ "$out" != *"pending; next session"* ]] || fail "check() must hide other output of a passing check: $out"
out="$(vcheck "Docker Engine" printf "note: iptables not checked: sudo needs a password (run 'sudo -v' first)\n")"
[[ "$out" == *$'\n'"    note: iptables not checked: sudo needs a password (run 'sudo -v' first)" ]] ||
  fail "check() must show a passing check's note line: $out"
out="$(vcheck "uv" printf 'uv 0.9.0\n')"
[[ "$(grep -c . <<<"$out")" -eq 1 && "$out" == *"[OK]"*"uv" ]] || fail "check() must show only [OK] for plain output: $out"

# --- single_container_runtime and docker_usable, from common.sh.
mkdir -p "$tmp/scr"
# A fake docker whose `context show` answers $FAKE_CONTEXT (default: default).
mkdir -p "$tmp/ctxbin"
cat >"$tmp/ctxbin/docker" <<'FAKE'
#!/usr/bin/env bash
if [[ "$1 $2" == "context show" ]]; then
  echo "${FAKE_CONTEXT:-default}"
  exit 0
fi
[[ -z "${FAKE_DOCKER_FAIL:-}" || "$1" != "$FAKE_DOCKER_FAIL" ]] || exit 1
exit 0
FAKE
chmod +x "$tmp/ctxbin/docker"
printf '#!/usr/bin/env bash\necho abc123def456\n' >"$tmp/scr/wslc-busy"
printf '#!/usr/bin/env bash\n' >"$tmp/scr/wslc-idle"
chmod +x "$tmp/scr/wslc-busy" "$tmp/scr/wslc-idle"
scr() { ( # scr [VAR=VALUE...]: run single_container_runtime in a clean environment
  unset DOCKER_HOST
  export PATH="$tmp/ctxbin:$PATH" DOCKER_DESKTOP_MARKER="$tmp/scr/no-marker" WSLC_EXE="$tmp/scr/wslc-idle"
  for kv in "$@"; do export "${kv?}"; done
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  single_container_runtime 2>&1
); }
scr >/dev/null || fail "single_container_runtime: a clean machine must pass"
touch "$tmp/scr/marker"
out="$(scr DOCKER_DESKTOP_MARKER="$tmp/scr/marker")" && fail "Docker Desktop marker must fail"
[[ "$out" == *"Docker Desktop"* ]] || fail "marker message must name Docker Desktop: $out"
scr DOCKER_HOST=tcp://x >/dev/null && fail "DOCKER_HOST=tcp://x must fail"
scr DOCKER_HOST=unix:///var/run/docker.sock >/dev/null || fail "the default DOCKER_HOST must pass"
scr FAKE_CONTEXT=desktop-linux >/dev/null && fail "a non-default docker context must fail"
out="$(scr WSLC_EXE="$tmp/scr/wslc-busy")" && fail "running wslc containers must fail"
[[ "$out" == *wslc* ]] || fail "wslc message must name wslc: $out"
scr WSLC_EXE="$tmp/scr/wslc-idle" >/dev/null || fail "an idle wslc must pass"
scr WSLC_EXE="$tmp/scr/missing" >/dev/null || fail "a missing wslc must pass"

du() { ( # du [VAR=VALUE...] STATE: run docker_usable with the group state forced
  export PATH="$tmp/ctxbin:$bin:$PATH" FAKE_GROUPS='alice docker' FAKE_MEMBERS='' FAKE_LOG="$tmp/du.log"
  for kv in "$@"; do export "${kv?}"; done
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  docker_usable 2>&1
); }
du >/dev/null || fail "docker_usable: all three commands succeed"
du FAKE_DOCKER_FAIL=buildx >/dev/null && fail "docker_usable: a failing buildx must fail"
out="$(du FAKE_GROUPS='alice sudo' FAKE_MEMBERS=alice)" || fail "docker_usable: pending with working commands must pass"
[[ "$out" == *"docker group membership is pending; it takes effect in the next session."* ]] ||
  fail "docker_usable: pending message missing: $out"
cat >"$tmp/ctxbin/sudo" <<'FAKE'
#!/usr/bin/env bash
echo "sudo: a password is required" >&2
exit 1
FAKE
chmod +x "$tmp/ctxbin/sudo"
out="$(du FAKE_GROUPS='alice sudo' FAKE_MEMBERS=alice)" || fail "docker_usable: refused sudo -n must pass"
[[ "$out" == *"not checked: needs sudo (run verify from a new session)"* ]] ||
  fail "docker_usable: not-checked message missing: $out"
rm "$tmp/ctxbin/sudo"

out="$(scr WSLC_EXE="$tmp/scr/missing")"
[[ "$out" == "wslc.exe not found or not executable at $tmp/scr/missing; WSL containers not checked." ]] ||
  fail "wslc-missing message wrong: $out"

# docker_substrate_verify with the group pending and sudo -n refused: no prompt, a pass.
cat >"$tmp/ctxbin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
exit 1
FAKE
chmod +x "$tmp/ctxbin/sudo"
: >"$tmp/sv.log"
sv() { ( # sv: the verify path of the substrate with the group pending and sudo refusing
  export PATH="$tmp/ctxbin:$bin:$PATH" FAKE_GROUPS='alice sudo' FAKE_MEMBERS=alice FAKE_LOG="$tmp/sv.log"
  export FAKE_STATE="$tmp/sv-state" DOCKER_GROUP_NONINTERACTIVE=1
  # shellcheck source=script/lib/common.sh
  source "$ROOT/script/lib/common.sh"
  docker_substrate_verify "$SCRIPT" "core,runtime-docker" 2>&1
); }
out="$(sv)" || fail "docker_substrate_verify: refused sudo -n must pass: $out"
[[ "$out" == *"not checked: needs sudo (run verify from a new session)"* ]] || fail "no not-checked message: $out"
while IFS= read -r line; do
  [[ "$line" == "sudo -n "* ]] || fail "sudo reached without -n: $line"
done <"$tmp/sv.log"
rm "$tmp/ctxbin/sudo"

echo 'docker-substrate tests passed.'
