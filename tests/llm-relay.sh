#!/usr/bin/env bash
# llm-relay: argument checks, the encoded PowerShell bridge, --check outcomes and the
# socat listener it starts. Windows PowerShell and socat are replaced by fakes, so this
# runs on any host.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

RELAY="$ROOT/chezmoi/dot_local/bin/executable_llm-relay"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export XDG_STATE_HOME="$tmp/state"

fail() {
  printf 'llm-relay test: %s\n' "$*" >&2
  exit 1
}

# A fake powershell.exe: answers like LM Studio, or refuses like a stopped server.
fake_ps() {
  local mode=$1 path="$tmp/ps-$1"
  if [[ "$mode" == ok ]]; then
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s/ps-args"\ncat >/dev/null\nprintf "HTTP/1.1 200 OK\\r\\n\\r\\n{}"\n' "$tmp" >"$path"
  else
    printf '#!/usr/bin/env bash\ncat >/dev/null\necho "No connection could be made because the target machine actively refused it" >&2\nexit 1\n' >"$path"
  fi
  chmod +x "$path"
  printf '%s' "$path"
}

# --help prints the usage block.
bash "$RELAY" --help | grep -q 'llm-relay \[port\]' || fail '--help does not print the usage'

# Ports are digits in range only: the value is interpolated into a PowerShell command.
for bad in abc 0 65536 '1;calc' '12 34' -5; do
  if LLM_RELAY_POWERSHELL="$(fake_ps ok)" bash "$RELAY" --check "$bad" >/dev/null 2>&1; then
    fail "port '$bad' was accepted"
  fi
done

# Outside WSL (no powershell.exe) it refuses with a clear message.
out="$(LLM_RELAY_POWERSHELL="$tmp/missing" bash "$RELAY" --check 2>&1 || true)"
grep -q 'runs inside WSL only' <<<"$out" || fail "missing-PowerShell message: $out"

# The bridge connects to Windows localhost on the given port and silences progress.
LLM_RELAY_POWERSHELL="$(fake_ps ok)" bash "$RELAY" --check 8080 >/dev/null
enc="$(grep -A1 -- '-EncodedCommand' "$tmp/ps-args" | tail -n 1)"
decoded="$(printf '%s' "$enc" | base64 -d | iconv -f UTF-16LE -t UTF-8)"
grep -qF "TcpClient('localhost',8080)" <<<"$decoded" || fail "bridge does not target localhost:8080: $decoded"
grep -qF "\$ProgressPreference='SilentlyContinue'" <<<"$decoded" || fail 'bridge does not silence progress'
grep -q -- '-NonInteractive' "$tmp/ps-args" || fail 'PowerShell is not started non-interactively'

# --check: success prints the HTTP status and exits 0.
out="$(LLM_RELAY_POWERSHELL="$(fake_ps ok)" bash "$RELAY" --check)"
grep -q 'LM Studio answered on Windows localhost:1234: HTTP/1.1 200 OK' <<<"$out" || fail "check success output: $out"

# --check: a refused connection names the fix and exits 1.
if out="$(LLM_RELAY_POWERSHELL="$(fake_ps refused)" bash "$RELAY" --check 2>&1)"; then
  fail 'check succeeded although the connection was refused'
fi
grep -q 'Start the server in LM Studio' <<<"$out" || fail "refused output: $out"

# serve. A fake docker prints each network's gateways from GW_BRIDGE and GW_K3D (an unset
# variable is a missing network), or fails when DOCKER_FAIL is set. A fake socat appends
# its argv to socat/<bind address>, records its pid, then sleeps; it exits at once, with
# FAIL_STATUS (default 1), when its address is FAIL_ADDR.
mkdir -p "$tmp/bin" "$tmp/nodocker"
cat >"$tmp/bin/docker" <<'EOF'
#!/usr/bin/env bash
[[ -z "${DOCKER_FAIL:-}" && "$1 $2 $4" == 'network inspect -f' ]] || exit 1
case "$3" in
  bridge) [[ -n "${GW_BRIDGE+x}" ]] && printf '%s\n' "$GW_BRIDGE" ;;
  k3d-lan) [[ -n "${GW_K3D+x}" ]] && printf '%s\n' "$GW_K3D" ;;
  *) exit 1 ;;
esac
EOF
cat >"$tmp/bin/socat" <<'EOF'
#!/usr/bin/env bash
addr="${1#*bind=}"
addr="${addr%%,*}"
printf '%s\n' "$@" >>"$SOCAT_DIR/$addr"
[[ "$addr" != "${FAIL_ADDR:-}" ]] || exit "${FAIL_STATUS:-1}"
printf '%s\n' "$$" >"$SOCAT_DIR/$addr.pid"
exec sleep 300
EOF
chmod +x "$tmp/bin/docker" "$tmp/bin/socat"
# A PATH with no docker at all: the fake socat plus only the tools the relay needs.
ln -s "$tmp/bin/socat" "$tmp/nodocker/socat"
for tool in bash readlink dirname mkdir iconv base64 tr head grep cat sleep; do
  ln -s "$(command -v "$tool")" "$tmp/nodocker/$tool"
done
export SOCAT_DIR="$tmp/socat"
PS_OK="$(fake_ps ok)"

relay_pid=
# Never leave a relay or a fake socat behind, whatever fails.
cleanup() {
  local pidfile
  [[ -z "$relay_pid" ]] || kill "$relay_pid" 2>/dev/null || true
  for pidfile in "$SOCAT_DIR"/*.pid; do
    if [[ -f "$pidfile" ]]; then
      kill "$(cat "$pidfile")" 2>/dev/null || true
    fi
  done
  rm -rf "$tmp"
}
trap cleanup EXIT

# start_relay ENV...: runs `llm-relay 4321` in the background under ENV and waits until every
# address it announced has a running fake socat. Job control gives the relay its own process
# group with SIGINT at its default, as in a terminal; a plain `&` would start it ignoring SIGINT.
start_relay() {
  local tries=0 announced started
  rm -rf "$SOCAT_DIR"
  mkdir -p "$SOCAT_DIR"
  set -m
  env LLM_RELAY_POWERSHELL="$PS_OK" "$@" bash "$RELAY" 4321 >"$tmp/out" 2>&1 &
  relay_pid=$!
  set +m
  while :; do
    announced="$(grep -c '^Relaying ' "$tmp/out" || true)"
    started="$(find "$SOCAT_DIR" -name '*.pid' | wc -l | tr -d ' ')"
    if grep -q 'host\.k3d\.internal\|no Docker gateway found' "$tmp/out" && ((announced == started)); then
      return 0
    fi
    kill -0 "$relay_pid" 2>/dev/null || return 0
    ((++tries < 100)) || fail "relay did not start: $(cat "$tmp/out")"
    sleep 0.1
  done
}

# wait_relay: waits up to 10 s for the relay to exit and sets relay_status.
wait_relay() {
  local tries=0
  while kill -0 "$relay_pid" 2>/dev/null; do
    ((++tries < 100)) || fail "relay did not exit: $(cat "$tmp/out")"
    sleep 0.1
  done
  relay_status=0
  wait "$relay_pid" || relay_status=$?
  relay_pid=
}

assert_no_socat() {
  local pidfile
  for pidfile in "$SOCAT_DIR"/*.pid; do
    [[ -f "$pidfile" ]] || continue
    ! kill -0 "$(cat "$pidfile")" 2>/dev/null || fail "socat still running: $pidfile"
  done
}

# stop_relay: the relay must still be running; Ctrl+C must end it with 130 (its INT trap),
# and every fake socat must be gone.
stop_relay() {
  kill -0 "$relay_pid" 2>/dev/null || fail "relay died before Ctrl+C: $(cat "$tmp/out")"
  kill -INT "$relay_pid"
  wait_relay
  ((relay_status == 130)) || fail "Ctrl+C left the relay with exit status $relay_status, not 130"
  assert_no_socat
}

# The addresses socat was started on, sorted, space-separated.
bound() { find "$SOCAT_DIR" -type f ! -name '*.pid' -exec basename {} \; | sort | tr '\n' ' '; }

# Two gateways: loopback plus both, each with the same listener options and --pump hand-off.
start_relay PATH="$tmp/bin:$PATH" GW_BRIDGE='172.17.0.1 ' GW_K3D='172.30.0.1 '
[[ "$(bound)" == '127.0.0.1 172.17.0.1 172.30.0.1 ' ]] || fail "bound: $(bound)"
for addr in 127.0.0.1 172.17.0.1 172.30.0.1; do
  grep -qx "TCP-LISTEN:4321,bind=$addr,reuseaddr,fork" "$SOCAT_DIR/$addr" || fail "socat listener: $(cat "$SOCAT_DIR/$addr")"
  grep -q '^EXEC:.*llm-relay --pump 4321$' "$SOCAT_DIR/$addr" || fail "socat EXEC: $(cat "$SOCAT_DIR/$addr")"
  grep -q "^Relaying $addr:4321 " "$tmp/out" || fail "no start-up line for $addr: $(cat "$tmp/out")"
done
grep -q 'host\.docker\.internal:4321/v1.*--add-host=host\.docker\.internal:host-gateway' "$tmp/out" || fail "no host.docker.internal line: $(cat "$tmp/out")"
grep -q '^Containers: .*host\.k3d\.internal:4321/v1' "$tmp/out" || fail "no host.k3d.internal line: $(cat "$tmp/out")"
stop_relay

# Bad values: never bound, each named in a warning; an address on both networks binds once.
# A leading zero (012.0.0.1) is refused: socat reads it as octal, so the text checked is not
# the address bound.
start_relay PATH="$tmp/bin:$PATH" GW_BRIDGE='172.17.0.1 0.0.0.0 fd00::1 ' GW_K3D='8.8.8.8 172.17.0.1 012.0.0.1 '
[[ "$(bound)" == '127.0.0.1 172.17.0.1 ' ]] || fail "bound: $(bound)"
(($(grep -c '^TCP-LISTEN' "$SOCAT_DIR/172.17.0.1") == 1)) || fail '172.17.0.1 was bound twice'
for bad in 0.0.0.0 8.8.8.8 fd00::1 012.0.0.1; do
  grep -qF "skipping $bad" "$tmp/out" || fail "no warning for $bad: $(cat "$tmp/out")"
done
stop_relay

# docker fails, or is absent from PATH: loopback only.
start_relay PATH="$tmp/bin:$PATH" DOCKER_FAIL=1 GW_BRIDGE='172.17.0.1 '
[[ "$(bound)" == '127.0.0.1 ' ]] || fail "bound with docker failing: $(bound)"
grep -qF 'llm-relay: no Docker gateway found (is docker running and usable without sudo?); containers cannot reach the relay.' "$tmp/out" || fail "no no-gateway line: $(cat "$tmp/out")"
! grep -q '^Containers:' "$tmp/out" || fail "Containers line with no gateway: $(cat "$tmp/out")"
stop_relay
start_relay PATH="$tmp/nodocker" GW_BRIDGE='172.17.0.1 '
[[ "$(bound)" == '127.0.0.1 ' ]] || fail "bound without docker: $(bound) $(cat "$tmp/out")"
stop_relay

# One listener ends, failing or with status 0: the relay stops the others and exits non-zero.
for status in 1 0; do
  start_relay PATH="$tmp/bin:$PATH" GW_BRIDGE='172.17.0.1 ' GW_K3D='172.30.0.1 ' FAIL_ADDR=172.30.0.1 FAIL_STATUS="$status"
  wait_relay
  ((relay_status != 0)) || fail "relay exited 0 after a listener ended with $status: $(cat "$tmp/out")"
  assert_no_socat
done

refute_match 'bind=0\.0\.0\.0|TCP-LISTEN:[0-9]+,fork' "$RELAY"

echo 'llm-relay tests passed.'
