#!/usr/bin/env bash
# script/gpu-check and its vendor libraries. Behaviour runs against fakes (powershell.exe,
# nvidia-smi.exe, nvidia-smi, lspci, docker, id) that replay fixtures under
# tests/fixtures/gpu, chosen per case by environment variables. Each case runs with a PATH
# of only the fakes it wants plus a fixed set of system tools, so a real nvidia-smi or
# lspci on the machine running the suite can neither leak in nor be shadowed afterwards.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}
SCRIPT="$ROOT/script/gpu-check"
FIX="$ROOT/tests/fixtures/gpu"
[[ -x "$SCRIPT" ]] || fail "script/gpu-check is missing or not executable"
[[ -f "$ROOT/script/lib/gpu.sh" && -f "$ROOT/script/lib/gpu-nvidia.sh" ]] || fail "script/lib/gpu.sh or gpu-nvidia.sh is missing"

refute_match 'curl|wget|\| *(ba)?sh|--force' "$SCRIPT" "$ROOT/script/lib/gpu.sh" "$ROOT/script/lib/gpu-nvidia.sh"
assert_match '^  gpu-check$' "$ROOT/script/test"
# Fixtures carry invented identifiers only: every UUID must start with the invented
# prefix, so a real hardware identifier cannot be pasted in unnoticed.
while IFS= read -r uuid; do
  [[ "$uuid" == GPU-00000000-* ]] || fail "fixture UUID $uuid does not start with GPU-00000000-"
done < <(grep -rhoE 'GPU-[0-9a-fA-F-]+' "$FIX")

A=GPU-00000000-1111-2222-3333-444444444444
B=GPU-00000000-5555-6666-7777-999999999999
L=GPU-00000000-aaaa-bbbb-cccc-eeeeeeeeeeee
O=GPU-00000000-1234-0000-0000-000000000000

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
sys="$tmp/sys"
mkdir -p "$bin" "$sys"
LOG="$tmp/fake.log"

# The system tools the scripts and fakes use, and nothing else.
for tool in bash cat comm cut dirname env grep jq sed sleep sort timeout; do
  path="$(command -v "$tool")" || fail "the suite needs $tool"
  ln -s "$path" "$sys/$tool"
done

# nvidia-smi: -L prints smi/<case>.L, no arguments prints the header; exit from .status.
cat >"$bin/nvidia-smi" <<'FAKE'
#!/usr/bin/env bash
printf 'nvidia-smi %s\n' "$*" >>"$FAKE_LOG"
c="$FAKE_FIX/smi/$FAKE_SMI_LINUX"
if [[ "${1:-}" == -L ]]; then cat "$c.L"; else cat "$c.header"; fi
[[ ! -e "$c.status" ]] || exit "$(cat "$c.status")"
FAKE
# nvidia-smi.exe: the same fixtures with interop's CRLF endings; FAKE_WIN_SLEEP hangs.
cat >"$bin/nvidia-smi.exe" <<'FAKE'
#!/usr/bin/env bash
printf 'nvidia-smi.exe %s\n' "$*" >>"$FAKE_LOG"
[[ -z "${FAKE_WIN_SLEEP:-}" ]] || exec sleep "$FAKE_WIN_SLEEP"
c="$FAKE_FIX/smi/$FAKE_SMI_WIN"
if [[ "${1:-}" == -L ]]; then sed 's/$/\r/' "$c.L"; else sed 's/$/\r/' "$c.header"; fi
[[ ! -e "$c.status" ]] || exit "$(cat "$c.status")"
FAKE
# powershell.exe: logs each argument in brackets, replays FAKE_PNP; FAKE_PNP_SLEEP hangs.
cat >"$bin/powershell.exe" <<'FAKE'
#!/usr/bin/env bash
{
  printf 'powershell.exe'
  printf ' [%s]' "$@"
  printf '\n'
} >>"$FAKE_LOG"
[[ -z "${FAKE_PNP_SLEEP:-}" ]] || exec sleep "$FAKE_PNP_SLEEP"
cat "$FAKE_PNP"
FAKE
# lspci -s DOMAIN:BUS:DEV.FN prints the line for that slot, without the domain, as lspci does.
cat >"$bin/lspci" <<'FAKE'
#!/usr/bin/env bash
printf 'lspci %s\n' "$*" >>"$FAKE_LOG"
[[ "${1:-}" == -s ]] || exit 2
grep "^${2#0000:} " "$FAKE_FIX/lspci.txt"
FAKE
# docker run ... nvidia-smi -L prints smi/<FAKE_SMI_DOCKER>.L.
cat >"$bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
c="$FAKE_FIX/smi/$FAKE_SMI_DOCKER"
cat "$c.L"
[[ ! -e "$c.status" ]] || exit "$(cat "$c.status")"
FAKE
# id: alice, in an active docker group, so docker_group_run runs docker directly.
cat >"$bin/id" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  -un) echo alice ;;
  -nG) echo 'alice docker' ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$bin"/*

# run ARGS...: inputs are PNP (pnp fixture name) or PNP_FILE (a path), WIN, LNX and DOCK
# (smi fixture names), SYSFS (sysfs fixture name), CUDA (cuda fixture name), WITHOUT (fakes
# to leave off PATH), PNP_SLEEP, WIN_SLEEP, TIMEOUT_S, OSRELEASE.
run() {
  local case_bin="$tmp/case" f pnp_file
  rm -rf "$case_bin"
  mkdir -p "$case_bin"
  for f in "$bin"/*; do
    [[ " ${WITHOUT:-} " == *" ${f##*/} "* ]] || ln -s "$f" "$case_bin/${f##*/}"
  done
  pnp_file="${PNP_FILE:-$FIX/pnp/${PNP:-intel}.txt}"
  : >"$LOG"
  STATUS=0
  OUT="$(
    PATH="$case_bin:$sys" FAKE_LOG="$LOG" FAKE_FIX="$FIX" FAKE_PNP="$pnp_file" \
      FAKE_SMI_WIN="${WIN:-perm}" FAKE_SMI_LINUX="${LNX:-nvml}" FAKE_SMI_DOCKER="${DOCK:-one}" \
      FAKE_PNP_SLEEP="${PNP_SLEEP:-}" FAKE_WIN_SLEEP="${WIN_SLEEP:-}" \
      GPU_CHECK_TIMEOUT="${TIMEOUT_S:-30}" GPU_SYSFS_ROOT="$FIX/sysfs/${SYSFS:-none}" \
      GPU_CUDA_ROOT="$FIX/cuda/${CUDA:-missing}" \
      KERNEL_OSRELEASE_FILE="$ROOT/tests/fixtures/osrelease/${OSRELEASE:-plain}" WSL_DISTRO_NAME="" \
      "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
# state STATE STATUS: exactly one state line, and it is this one; the exit is STATUS.
state() {
  local lines
  lines="$(grep -c '^gpu nvidia: ' <<<"$OUT" || true)"
  [[ "$lines" -eq 1 ]] || fail "$CASE: expected one state line, got $lines: $OUT"
  grep -qx "gpu nvidia: $1" <<<"$OUT" || fail "$CASE: expected 'gpu nvidia: $1': $OUT"
  [[ "$STATUS" -eq "$2" ]] || fail "$CASE: expected exit $2, got $STATUS: $OUT"
}
has_line() { grep -qxF -- "$1" <<<"$OUT" || fail "$CASE: expected the line '$1' in: $OUT"; }
has() { [[ "$OUT" == *"$1"* ]] || fail "$CASE: expected '$1' in: $OUT"; }
lacks() { [[ "$OUT" != *"$1"* ]] || fail "$CASE: did not expect '$1' in: $OUT"; }
called() { grep -q -- "$1" "$LOG" || fail "$CASE: expected a call matching '$1': $(cat "$LOG")"; }
not_called() { ! grep -q -- "$1" "$LOG" || fail "$CASE: expected no call matching '$1': $(cat "$LOG")"; }
WSL=(--target wsl --vendors nvidia)
LINUX=(--target linux --vendors nvidia)
RECOVERY='Recovery: stop GPU containers, run "wsl --shutdown" in Windows, make sure the GPU is attached, then reopen the distro.'

# --- usage ----------------------------------------------------------------------------
for args in '' '--target wsl' '--vendors' '--vendors nvidia --target' '--vendors nvidia --target mac' '--bogus'; do
  CASE="usage '$args'"
  # shellcheck disable=SC2086
  run $args
  [[ "$STATUS" -eq 1 && "$OUT" == *Usage* || "$STATUS" -eq 1 && "$OUT" == *'requires a value'* ]] ||
    fail "$CASE: expected a usage error, got $STATUS: $OUT"
done

# --- wsl ------------------------------------------------------------------------------
CASE='wsl: eGPU unplugged (this machine)'
PNP=intel LNX=nvml WIN=perm run "${WSL[@]}"
state absent 0
has_line 'note: no NVIDIA GPU present (an eGPU must be attached before WSL starts)'
has_line 'note: other GPUs (not used by containers): Intel(R) Graphics'
lacks 'Remote Display'
# Windows' "insufficient permissions" text is never consulted for presence.
not_called 'nvidia-smi.exe'
# shellcheck disable=SC2016  # the literal PowerShell text, not a shell expansion
called '^powershell.exe \[-NoProfile\] \[-NonInteractive\] \[-Command\] \[Get-PnpDevice -PresentOnly -Class Display | ForEach-Object { "\$(\$_.InstanceId)`t\$(\$_.FriendlyName)" }\]$'

CASE='wsl: eGPU plugged in (this machine)'
PNP=intel-nvidia WIN=one LNX=one run "${WSL[@]}"
state present 0
has_line "  $A  NVIDIA GeForce RTX 4090"
has_line 'note: other GPUs (not used by containers): Intel(R) Graphics'
lacks 'NVIDIA GeForce RTX 4090;'

CASE='wsl: plugged in, PnP output with CRLF endings'
plugged="$OUT"
sed 's/$/\r/' "$FIX/pnp/intel-nvidia.txt" >"$tmp/intel-nvidia-crlf.txt"
PNP_FILE="$tmp/intel-nvidia-crlf.txt" WIN=one LNX=one run "${WSL[@]}"
[[ "$OUT" == "$plugged" && "$STATUS" -eq 0 ]] || fail "$CASE: CRLF must parse identically: $OUT"
[[ "$OUT" != *$'\r'* ]] || fail "$CASE: a carriage return reached the output"

CASE='wsl: attached while WSL ran (Linux NVML fails)'
PNP=intel-nvidia WIN=one LNX=nvml run "${WSL[@]}"
state stale 1
has_line "Windows sees: NVIDIA GeForce RTX 4090 ($A)"
has_line 'This distro sees: none'
has_line "$RECOVERY"

CASE='wsl: two NVIDIA GPUs, the distro sees one'
PNP=intel-nvidia2 WIN=two LNX=one run "${WSL[@]}"
state stale 1
has_line "Windows sees: NVIDIA GeForce RTX 4090 ($A), NVIDIA GeForce RTX 4080 ($B)"
has_line "This distro sees: NVIDIA GeForce RTX 4090 ($A)"
has_line "$RECOVERY"

CASE='wsl: two NVIDIA GPUs, both seen'
PNP=intel-nvidia2 WIN=two LNX=two run "${WSL[@]}"
state present 0
has_line "  $A  NVIDIA GeForce RTX 4090"
has_line "  $B  NVIDIA GeForce RTX 4080"

CASE='wsl: built-in laptop GPU and Intel iGPU (lower-case vendor id in PnP)'
PNP=laptop WIN=laptop LNX=laptop run "${WSL[@]}"
state present 0
has_line "  $L  NVIDIA GeForce RTX 4070 Laptop GPU"
has_line 'note: other GPUs (not used by containers): Intel(R) Iris(R) Xe Graphics'

CASE='wsl: AMD only, no NVIDIA user space at all'
PNP=amd WITHOUT='nvidia-smi nvidia-smi.exe' run "${WSL[@]}"
state absent 0
has_line 'note: other GPUs (not used by containers): AMD Radeon RX 7900 XTX'

CASE='wsl: only the virtual Basic Display adapter'
PNP=basic LNX=nvml run "${WSL[@]}"
state absent 0
lacks 'other GPUs'
lacks 'Basic Display'
basic="$OUT"
CASE='wsl: Basic Display with CRLF endings'
sed 's/$/\r/' "$FIX/pnp/basic.txt" >"$tmp/basic-crlf.txt"
PNP_FILE="$tmp/basic-crlf.txt" LNX=nvml run "${WSL[@]}"
[[ "$OUT" == "$basic" && "$STATUS" -eq 0 ]] || fail "$CASE: CRLF must parse identically: $OUT"

CASE='wsl: NVIDIA in PnP, nvidia-smi.exe permissions fault'
PNP=intel-nvidia WIN=perm LNX=one run "${WSL[@]}"
state failed 1
has 'NVIDIA-SMI has failed because you do not have sufficient permissions. Please try running as an administrator.'
lacks 'Recovery:'

CASE='wsl: powershell.exe exits 0 with no output'
: >"$tmp/empty-pnp.txt"
PNP_FILE="$tmp/empty-pnp.txt" LNX=nvml run "${WSL[@]}"
state failed 1
has 'Windows PnP query returned nothing'

CASE='wsl: no NVIDIA in PnP, but the distro lists a GPU'
PNP=intel WIN=perm LNX=one run "${WSL[@]}"
state failed 1
has "$A"

CASE='wsl: no NVIDIA in PnP, nvidia-smi fails another way'
PNP=intel LNX=perm run "${WSL[@]}"
state failed 1
has 'sufficient permissions'

CASE='wsl: NVIDIA in PnP, the distro lists a GPU Windows does not'
PNP=intel-nvidia WIN=one LNX=other run "${WSL[@]}"
state failed 1
has "$O"
has "$A"
lacks 'Recovery:'

CASE='wsl: NVIDIA in PnP, nvidia-smi fails another way in the distro'
PNP=intel-nvidia WIN=one LNX=perm run "${WSL[@]}"
state failed 1
has 'sufficient permissions'

CASE='wsl: NVIDIA in PnP, nvidia-smi missing in the distro'
PNP=intel-nvidia WIN=one WITHOUT=nvidia-smi run "${WSL[@]}"
state failed 1
has 'nvidia-smi'

CASE='wsl: NVIDIA in PnP, nvidia-smi.exe not runnable'
PNP=intel-nvidia LNX=one WITHOUT=nvidia-smi.exe run "${WSL[@]}"
state failed 1
has 'nvidia-smi.exe'

CASE='wsl: nvidia-smi.exe hangs'
SECONDS=0
PNP=intel-nvidia LNX=one WIN_SLEEP=5 TIMEOUT_S=1 run "${WSL[@]}"
state failed 1
has_line 'failed: nvidia-smi.exe -L timed out'
((SECONDS < 4)) || fail "$CASE: the timeout did not stop nvidia-smi.exe (${SECONDS}s)"

CASE='wsl: powershell.exe missing'
WITHOUT=powershell.exe run "${WSL[@]}"
state failed 1
has 'failed: powershell.exe'

CASE='wsl: powershell.exe hangs'
SECONDS=0
PNP_SLEEP=5 TIMEOUT_S=1 run "${WSL[@]}"
state failed 1
has_line 'failed: Windows PnP query timed out'
((SECONDS < 4)) || fail "$CASE: the timeout did not stop powershell.exe (${SECONDS}s)"

# --- linux ----------------------------------------------------------------------------
CASE='linux: no NVIDIA device in sysfs'
SYSFS=none run "${LINUX[@]}"
state absent 0
has_line 'note: no NVIDIA GPU present'
lacks 'eGPU'
lacks 'other GPUs'
not_called 'nvidia-smi'
not_called 'powershell.exe'

CASE='linux: one NVIDIA device, nvidia-smi lists it'
SYSFS=nvidia LNX=one-linux run "${LINUX[@]}"
state present 0
has_line "  $A  NVIDIA GeForce RTX 4090"
lacks 'other GPUs'

CASE='linux: NVIDIA device, no nvidia-smi'
SYSFS=nvidia WITHOUT=nvidia-smi run "${LINUX[@]}"
state failed 1
has 'setup-dev-linux'

CASE='linux: NVIDIA device, nvidia-smi fails'
SYSFS=nvidia LNX=nvml run "${LINUX[@]}"
state failed 1
has 'setup-dev-linux'
has 'Failed to initialize NVML'

CASE='linux: two NVIDIA devices, nvidia-smi lists one'
SYSFS=nvidia2 LNX=one-linux run "${LINUX[@]}"
state failed 1
has 'NVIDIA Corporation AD102 [GeForce RTX 4090] (rev a1)'
has 'NVIDIA Corporation AD103 [GeForce RTX 4080] (rev a1)'
has "$A"
lacks 'stale'

CASE='linux: AMD only'
SYSFS=amd run "${LINUX[@]}"
state absent 0
has_line 'note: other GPUs (not used by containers): Advanced Micro Devices, Inc. [AMD/ATI] Navi 31 [Radeon RX 7900 XT/7900 XTX] (rev c8)'

CASE='linux: AMD only, no lspci'
SYSFS=amd WITHOUT=lspci run "${LINUX[@]}"
state absent 0
has_line 'note: other GPUs (not used by containers): PCI device 1002:744c'

CASE='default target from the kernel release (plain Linux)'
SYSFS=none OSRELEASE=plain run --vendors nvidia
state absent 0
has_line 'note: no NVIDIA GPU present'
not_called 'powershell.exe'

CASE='default target from the kernel release (WSL)'
PNP=intel OSRELEASE=wsl run --vendors nvidia
state absent 0
has_line 'note: no NVIDIA GPU present (an eGPU must be attached before WSL starts)'

# --- CUDA toolkit note ----------------------------------------------------------------
CASE='cuda: toolkit 13.6, driver CUDA UMD 13.5'
PNP=intel-nvidia WIN=one LNX=one CUDA=13.6 run "${WSL[@]}"
state present 0
has_line 'note: CUDA toolkit 13.6 is newer than the driver supports (13.5); update the NVIDIA driver'

CASE='cuda: toolkit 13.5, driver 13.5'
PNP=intel-nvidia WIN=one LNX=one CUDA=13.5 run "${WSL[@]}"
state present 0
lacks 'CUDA toolkit'

CASE='cuda: no toolkit installed'
PNP=intel-nvidia WIN=one LNX=one run "${WSL[@]}"
lacks 'CUDA'

CASE='cuda: toolkit 13.6, no GPU'
PNP=intel LNX=nvml CUDA=13.6 run "${WSL[@]}"
state absent 0
has_line 'note: CUDA toolkit version not compared (no GPU)'

CASE='cuda: linux, toolkit 13.6, driver "CUDA Version: 13.0"'
SYSFS=nvidia LNX=one-linux CUDA=13.6 run "${LINUX[@]}"
state present 0
has_line 'note: CUDA toolkit 13.6 is newer than the driver supports (13.0); update the NVIDIA driver'

# --- --container ----------------------------------------------------------------------
CASE='container: same UUID'
PNP=intel-nvidia WIN=one LNX=one DOCK=one run "${WSL[@]}" --container
state present 0
called '^docker run --rm --gpus all ubuntu:26.04 nvidia-smi -L$'
lacks 'failed'

CASE='container: different UUID'
PNP=intel-nvidia WIN=one LNX=one DOCK=other run "${WSL[@]}" --container
state present 1
has_line "failed: the container sees NVIDIA GeForce RTX 4090 ($O), the distro sees NVIDIA GeForce RTX 4090 ($A)"

CASE='container: docker run fails'
PNP=intel-nvidia WIN=one LNX=one DOCK=perm run "${WSL[@]}" --container
state present 1
has 'failed: '
has 'sufficient permissions'

CASE='container: no GPU'
PNP=intel LNX=nvml run "${WSL[@]}" --container
state absent 0
has_line 'note: container check skipped (no GPU)'
not_called '^docker'

CASE='container: stale GPU is not probed'
PNP=intel-nvidia WIN=one LNX=nvml run "${WSL[@]}" --container
state stale 1
not_called '^docker'

# --- vendor structure -----------------------------------------------------------------
# Sourcing gpu.sh defines functions and nothing else: verify sources it.
side_effects="$(
  bash -c '
    source "$1/script/lib/common.sh"
    before="" after=""
    before="$(compgen -v | sort)"
    source "$1/script/lib/gpu.sh"
    after="$(compgen -v | sort)"
    [[ "$before" == "$after" ]] || printf "new variables: %s\n" "$(comm -13 <(printf "%s\n" "$before") <(printf "%s\n" "$after"))"
  ' _ "$ROOT" 2>&1
)"
[[ -z "$side_effects" ]] || fail "sourcing script/lib/gpu.sh must have no side effects: $side_effects"

vendors_for() {
  bash -c 'source "$1/script/lib/common.sh"; source "$1/script/lib/gpu.sh"; gpu_vendors_for_profiles "$2"' _ "$ROOT" "$1"
}
[[ "$(vendors_for core)" == "" ]] || fail "gpu_vendors_for_profiles core must be empty"
[[ "$(vendors_for core,gpu-cuda)" == nvidia ]] || fail "gpu_vendors_for_profiles core,gpu-cuda must be nvidia"
[[ "$(vendors_for core,gpu-nvidia,gpu-cuda)" == nvidia ]] || fail "gpu_vendors_for_profiles must deduplicate"
[[ "$(vendors_for gpu-nvidia,runtime-docker)" == nvidia ]] || fail "gpu_vendors_for_profiles gpu-nvidia must be nvidia"

vendor_name() {
  bash -c 'source "$1/script/lib/common.sh"; source "$1/script/lib/gpu.sh"; gpu_vendor_name "$2"' _ "$ROOT" "$1"
}
for pair in 10de=NVIDIA 10DE=NVIDIA 1002=AMD 8086=Intel 1234=; do
  [[ "$(vendor_name "${pair%%=*}")" == "${pair#*=}" ]] || fail "gpu_vendor_name ${pair%%=*} must be '${pair#*=}'"
done

# Every vendor the profile map can return has its module and state function, so a
# half-added vendor fails here. The list is read from the function's own case arms.
mapped="$(
  bash -c 'source "$1/script/lib/common.sh"; source "$1/script/lib/gpu.sh"; declare -f gpu_vendors_for_profiles' _ "$ROOT" |
    grep -oE 'vendor=[a-z0-9]+' | cut -d= -f2 | sort -u
)"
[[ -n "$mapped" ]] || fail "no vendor found in gpu_vendors_for_profiles; the completeness check would be vacuous"
for vendor in $mapped; do
  lib="$ROOT/script/lib/gpu-$vendor.sh"
  [[ -f "$lib" ]] || fail "vendor $vendor has no $lib"
  bash -c 'source "$1/script/lib/common.sh"; source "$1/script/lib/gpu.sh"; source "$2"; declare -F "gpu_vendor_state_$3" >/dev/null && declare -F "gpu_vendor_container_$3" >/dev/null' \
    _ "$ROOT" "$lib" "$vendor" || fail "$lib must define gpu_vendor_state_$vendor and gpu_vendor_container_$vendor"
done

CASE='unknown vendor'
run --target wsl --vendors bogus
[[ "$STATUS" -eq 1 ]] || fail "$CASE: expected exit 1, got $STATUS: $OUT"
has_line 'failed: unknown GPU vendor bogus'
not_called 'powershell.exe'

CASE='vendor name that is a path'
run --target wsl --vendors ../lib/gpu-nvidia
[[ "$STATUS" -eq 1 ]] || fail "$CASE: expected exit 1, got $STATUS: $OUT"
has_line 'failed: unknown GPU vendor ../lib/gpu-nvidia'
lacks 'gpu nvidia:'

# The name check runs before sourcing, not only before calling. In a sandbox copy where a
# directory script/lib/gpu-x/ exists, 'x/../../../planted' resolves to a real file.
CASE='vendor name that would reach a planted file'
box="$tmp/box"
mkdir -p "$box/script/lib/gpu-x"
cp "$ROOT/script/gpu-check" "$box/script/"
cp "$ROOT/script/lib/common.sh" "$ROOT/script/lib/gpu.sh" "$box/script/lib/"
printf ': >"%s/planted-ran"\ngpu_vendor_state_x() { echo "gpu x: present"; }\n' "$tmp" >"$box/planted.sh"
[[ -f "$box/script/lib/gpu-x/../../../planted.sh" ]] || fail "$CASE: the sandbox path does not resolve; the case would be vacuous"
SCRIPT="$box/script/gpu-check" run --target wsl --vendors 'x/../../../planted'
[[ ! -e "$tmp/planted-ran" ]] || fail "$CASE: gpu-check sourced a file outside script/lib"
[[ "$STATUS" -eq 1 ]] || fail "$CASE: expected exit 1, got $STATUS: $OUT"
has_line 'failed: unknown GPU vendor x/../../../planted'

CASE='known and unknown vendor together'
PNP=intel-nvidia WIN=one LNX=one run --target wsl --vendors nvidia,bogus
state present 1
has_line 'failed: unknown GPU vendor bogus'

# verify: the GPU check runs when the profiles select a vendor, and sits OUTSIDE the
# runtime-docker block, so gpu-cuda alone (no Docker) is still checked.
VERIFY="$ROOT/script/verify"
# shellcheck disable=SC2016  # literal text of verify
assert_match '^source "\$ROOT/script/lib/gpu.sh"$' "$VERIFY"
# shellcheck disable=SC2016  # literal text of verify
assert_match '^vendors="\$\(gpu_vendors_for_profiles "\$profiles"\)"$' "$VERIFY"
# shellcheck disable=SC2016  # literal text of verify
assert_match '^if \[\[ -n "\$vendors" \]\]; then$' "$VERIFY"
# shellcheck disable=SC2016  # literal text of verify
assert_match '^  check "GPU \(\$vendors\)" "\$ROOT/script/gpu-check" --target "\$target" --vendors "\$vendors"$' "$VERIFY"
in_docker=0
gpu_lines=0
while IFS= read -r line; do
  # shellcheck disable=SC2016  # literal text of verify
  case "$line" in
    'if [[ ",$profiles," == *,runtime-docker,* ]]; then') in_docker=1 ;;
    fi) in_docker=0 ;;
    *'script/gpu-check'*)
      ((in_docker == 0)) || fail "verify runs gpu-check inside the runtime-docker block"
      gpu_lines=$((gpu_lines + 1))
      ;;
  esac
done <"$VERIFY"
((gpu_lines == 1)) || fail "verify must call script/gpu-check exactly once, found $gpu_lines"
# shellcheck source=script/lib/gpu.sh
source "$ROOT/script/lib/gpu.sh"
[[ "$(gpu_vendors_for_profiles core,gpu-cuda)" == nvidia ]] || fail "core,gpu-cuda must select nvidia"
[[ -z "$(gpu_vendors_for_profiles core,dev)" ]] || fail "core,dev must select no vendor"

echo 'gpu-check tests passed.'
