#!/usr/bin/env bash
# NVIDIA GPU state for script/gpu-check. Sourced after script/lib/common.sh and
# script/lib/gpu.sh, never run; defines functions only.
#
# Any number and kind of NVIDIA GPU (built-in, desktop, external): nothing assumes GPU 0
# or a single GPU. GPUs are compared by UUID from `nvidia-smi -L` (Linux, from
# /usr/lib/wsl/lib on WSL) and `nvidia-smi.exe -L` (Windows, through interop), never by
# driver version: the two print different versions for the same driver.
#
# Windows presence comes only from PnP (gpu_display_devices, vendor id 10de). The
# nvidia-smi.exe "insufficient permissions" text is what Windows prints with no GPU AND
# for a genuine permissions fault, so it is never read as "no GPU".
#
# Test-only override: GPU_CUDA_ROOT (default /usr/local/cuda).

# gpu_vendor_state_nvidia TARGET DEVICES: print "gpu nvidia: <state>" and details.
# DEVICES is gpu_display_devices output. Returns 0 for present and absent, 1 for stale and
# failed.
gpu_vendor_state_nvidia() {
  local target="$1" devices="$2" count=0 line
  while IFS= read -r line; do
    [[ "$line" != 10de$'\t'* ]] || count=$((count + 1))
  done <<<"$devices"
  case "$target" in
    wsl) gpu_nvidia_state_wsl "$count" ;;
    linux) gpu_nvidia_state_linux "$count" "$devices" ;;
    *)
      gpu_nvidia_failed "unknown target $target"
      return 1
      ;;
  esac
}

# The Linux list: sets GPU_NVIDIA_STATUS (127 when nvidia-smi is not installed),
# GPU_NVIDIA_OUT and GPU_NVIDIA_LIST ("UUID<TAB>name" lines).
gpu_nvidia_linux() {
  GPU_NVIDIA_STATUS=0
  if command -v nvidia-smi >/dev/null 2>&1; then
    GPU_NVIDIA_OUT="$(nvidia-smi -L 2>&1)" || GPU_NVIDIA_STATUS=$?
  else
    GPU_NVIDIA_STATUS=127
    GPU_NVIDIA_OUT='nvidia-smi not found'
  fi
  GPU_NVIDIA_LIST="$(gpu_nvidia_parse "$GPU_NVIDIA_OUT")"
}

# The measured "no GPU" signal of Linux nvidia-smi: exit 255, "Failed to initialize NVML".
gpu_nvidia_linux_no_gpu() {
  ((GPU_NVIDIA_STATUS == 255)) && [[ "$GPU_NVIDIA_OUT" == *'Failed to initialize NVML'* ]]
}

# gpu_nvidia_parse TEXT: `nvidia-smi -L` lines to "UUID<TAB>name"; CR and MIG lines dropped.
gpu_nvidia_parse() {
  local line re='^GPU [0-9]+: (.*) \(UUID: (GPU-[0-9a-fA-F-]+)\)$'
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ "$line" =~ $re ]] || continue
    printf '%s\t%s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
  done <<<"$1"
}

# gpu_nvidia_uuids LIST: the sorted UUIDs of a parsed list.
gpu_nvidia_uuids() {
  [[ -z "$1" ]] || cut -f1 <<<"$1" | sort -u
}

# gpu_nvidia_describe LIST: "name (UUID), name (UUID)", or "none".
gpu_nvidia_describe() {
  local line out=""
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    out+="${line#*$'\t'} (${line%%$'\t'*}), "
  done <<<"$1"
  out="${out%, }"
  printf '%s\n' "${out:-none}"
}

# gpu_nvidia_failed REASON [OUTPUT]: the failed state line, the reason, the output indented.
gpu_nvidia_failed() {
  printf 'gpu nvidia: failed\nfailed: %s\n' "$1"
  [[ -z "${2-}" ]] || gpu_nvidia_indent "$2"
}

gpu_nvidia_absent() {
  printf 'gpu nvidia: absent\n%s\n' "$1"
  gpu_nvidia_cuda_note absent
}

# gpu_nvidia_present LIST: the state line, then each GPU as "  <UUID>  <name>".
gpu_nvidia_present() {
  local line
  printf 'gpu nvidia: present\n'
  while IFS= read -r line; do
    printf '  %s  %s\n' "${line%%$'\t'*}" "${line#*$'\t'}"
  done <<<"$1"
  gpu_nvidia_cuda_note present
}

# --target wsl, the design's wsl table. COUNT is the NVIDIA devices in Windows PnP.
gpu_nvidia_state_wsl() {
  local count="$1" win_out win_status=0 win_list win_uuids linux_uuids
  gpu_nvidia_linux
  if ((count == 0)); then
    if ((GPU_NVIDIA_STATUS == 0)) && [[ -n "$GPU_NVIDIA_LIST" ]]; then
      gpu_nvidia_failed "Windows has no NVIDIA display device, but this distro sees: $(gpu_nvidia_describe "$GPU_NVIDIA_LIST") (inconsistent)"
      return 1
    fi
    # No device and no NVIDIA user space at all (no Windows NVIDIA driver, so no
    # /usr/lib/wsl/lib/nvidia-smi) is the plainest absent: an Intel- or AMD-only machine.
    if gpu_nvidia_linux_no_gpu || ((GPU_NVIDIA_STATUS == 127)); then
      gpu_nvidia_absent 'note: no NVIDIA GPU present (an eGPU must be attached before WSL starts)'
      return 0
    fi
    gpu_nvidia_failed "nvidia-smi -L in this distro failed (status $GPU_NVIDIA_STATUS):" "$GPU_NVIDIA_OUT"
    return 1
  fi

  if ! command -v nvidia-smi.exe >/dev/null 2>&1; then
    gpu_nvidia_failed 'nvidia-smi.exe is not runnable (WSL interop is off, or the Windows NVIDIA driver is not installed)'
    return 1
  fi
  win_out="$(timeout "${GPU_CHECK_TIMEOUT:-30}" nvidia-smi.exe -L 2>&1 </dev/null)" || win_status=$?
  if ((win_status == 124)); then
    gpu_nvidia_failed 'nvidia-smi.exe -L timed out'
    return 1
  fi
  if ((win_status != 0)); then
    gpu_nvidia_failed "nvidia-smi.exe -L exited $win_status although Windows has an NVIDIA display device (a driver or permission fault):" "$win_out"
    return 1
  fi
  win_list="$(gpu_nvidia_parse "$win_out")"
  if [[ -z "$win_list" ]]; then
    gpu_nvidia_failed 'nvidia-smi.exe -L listed no GPU although Windows has an NVIDIA display device:' "$win_out"
    return 1
  fi

  if ((GPU_NVIDIA_STATUS == 0)) && [[ -n "$GPU_NVIDIA_LIST" ]]; then
    win_uuids="$(gpu_nvidia_uuids "$win_list")"
    linux_uuids="$(gpu_nvidia_uuids "$GPU_NVIDIA_LIST")"
    if [[ "$win_uuids" == "$linux_uuids" ]]; then
      gpu_nvidia_present "$GPU_NVIDIA_LIST"
      return 0
    fi
    # A strict subset is a WSL VM started before a GPU was attached; anything else is not.
    if [[ -z "$(comm -13 <(printf '%s\n' "$win_uuids") <(printf '%s\n' "$linux_uuids"))" ]]; then
      gpu_nvidia_stale "$win_list" "$GPU_NVIDIA_LIST"
      return 1
    fi
    gpu_nvidia_failed "Windows sees $(gpu_nvidia_describe "$win_list"), but this distro sees $(gpu_nvidia_describe "$GPU_NVIDIA_LIST")"
    return 1
  fi
  if gpu_nvidia_linux_no_gpu; then
    gpu_nvidia_stale "$win_list" ""
    return 1
  fi
  gpu_nvidia_failed "nvidia-smi -L in this distro failed (status $GPU_NVIDIA_STATUS):" "$GPU_NVIDIA_OUT"
  return 1
}

gpu_nvidia_stale() {
  printf 'gpu nvidia: stale\n'
  printf 'Windows sees: %s\n' "$(gpu_nvidia_describe "$1")"
  printf 'This distro sees: %s\n' "$(gpu_nvidia_describe "$2")"
  printf '%s\n' 'Recovery: stop GPU containers, run "wsl --shutdown" in Windows, make sure the GPU is attached, then reopen the distro.'
}

# --target linux, the design's linux table. COUNT is the NVIDIA devices in sysfs. No stale:
# there is no VM between the GPU and the distro.
gpu_nvidia_state_linux() {
  local count="$1" devices="$2" listed=0 line names=""
  local driver_owner="it belongs to the distro's own setup (setup-dev-linux), never this repository"
  if ((count == 0)); then
    gpu_nvidia_absent 'note: no NVIDIA GPU present'
    return 0
  fi
  gpu_nvidia_linux
  if ((GPU_NVIDIA_STATUS == 127)); then
    gpu_nvidia_failed "the NVIDIA driver is not loaded (nvidia-smi not found); $driver_owner"
    return 1
  fi
  if ((GPU_NVIDIA_STATUS != 0)); then
    gpu_nvidia_failed "the NVIDIA driver is not loaded (nvidia-smi -L exited $GPU_NVIDIA_STATUS); $driver_owner" "$GPU_NVIDIA_OUT"
    return 1
  fi
  while IFS= read -r line; do
    [[ -z "$line" ]] || listed=$((listed + 1))
  done <<<"$GPU_NVIDIA_LIST"
  if ((listed < count)); then
    while IFS= read -r line; do
      [[ "$line" != 10de$'\t'* ]] || names+="${line#*$'\t'}; "
    done <<<"$devices"
    gpu_nvidia_failed "nvidia-smi lists $listed of the $count NVIDIA GPUs on the PCI bus" \
      "PCI bus: ${names%; }"$'\n'"nvidia-smi: $(gpu_nvidia_describe "$GPU_NVIDIA_LIST")"
    return 1
  fi
  gpu_nvidia_present "$GPU_NVIDIA_LIST"
}

# gpu_nvidia_cuda_note STATE: with a CUDA toolkit installed, compare its version with the
# CUDA version the driver supports (the nvidia-smi header). A note, never a failure.
gpu_nvidia_cuda_note() {
  local file="${GPU_CUDA_ROOT:-/usr/local/cuda}/version.json" toolkit header tmaj tmin dmaj dmin
  [[ -e "$file" ]] || return 0
  if [[ "$1" != present ]]; then
    printf 'note: CUDA toolkit version not compared (no GPU)\n'
    return 0
  fi
  toolkit="$(jq -r .cuda.version "$file" 2>/dev/null)" || toolkit=""
  if [[ ! "$toolkit" =~ ^([0-9]+)\.([0-9]+) ]]; then
    printf 'note: CUDA toolkit version not compared (cannot read it from %s)\n' "$file"
    return 0
  fi
  tmaj="${BASH_REMATCH[1]}" tmin="${BASH_REMATCH[2]}"
  header="$(nvidia-smi 2>&1)" || header=""
  if [[ ! "$header" =~ CUDA\ (UMD\ )?Version:\ *([0-9]+)\.([0-9]+) ]]; then
    printf 'note: CUDA toolkit version not compared (nvidia-smi did not report the driver'"'"'s CUDA version)\n'
    return 0
  fi
  dmaj="${BASH_REMATCH[2]}" dmin="${BASH_REMATCH[3]}"
  if ((10#$tmaj > 10#$dmaj || (10#$tmaj == 10#$dmaj && 10#$tmin > 10#$dmin))); then
    printf 'note: CUDA toolkit %s.%s is newer than the driver supports (%s.%s); update the NVIDIA driver\n' \
      "$tmaj" "$tmin" "$dmaj" "$dmin"
  fi
}

# gpu_vendor_container_nvidia: run nvidia-smi -L in a GPU container (the Container Toolkit
# injects it into plain ubuntu:26.04; the tag has no digest, per ADR-011) and require the
# same UUIDs the distro sees. Prints a `failed:` line and returns 1 otherwise.
gpu_vendor_container_nvidia() {
  local out status=0 list
  gpu_nvidia_linux
  out="$(docker_group_run docker run --rm --gpus all ubuntu:26.04 nvidia-smi -L 2>&1)" || status=$?
  if ((status != 0)); then
    printf 'failed: the GPU container did not run (status %s):\n' "$status"
    gpu_nvidia_indent "$out"
    return 1
  fi
  list="$(gpu_nvidia_parse "$out")"
  if [[ "$(gpu_nvidia_uuids "$list")" != "$(gpu_nvidia_uuids "$GPU_NVIDIA_LIST")" ]]; then
    printf 'failed: the container sees %s, the distro sees %s\n' \
      "$(gpu_nvidia_describe "$list")" "$(gpu_nvidia_describe "$GPU_NVIDIA_LIST")"
    return 1
  fi
  printf 'container sees the same GPUs: %s\n' "$(gpu_nvidia_describe "$list")"
}

gpu_nvidia_indent() {
  local line
  while IFS= read -r line; do
    printf '  %s\n' "${line%$'\r'}"
  done <<<"$1"
}
