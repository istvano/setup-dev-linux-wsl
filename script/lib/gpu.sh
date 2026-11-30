#!/usr/bin/env bash
# Vendor-neutral GPU helpers for script/gpu-check and script/verify. Sourced after
# script/lib/common.sh, never run. Sourcing defines functions and nothing else: verify
# sources this file, and tests/gpu-check.sh asserts it adds no variables.
#
# Vendor knowledge lives in script/lib/gpu-<vendor>.sh. Adding a vendor is three pieces:
# that file with gpu_vendor_state_<vendor> and gpu_vendor_container_<vendor>, a profile,
# and a case arm in gpu_vendors_for_profiles below. tests/gpu-check.sh reads the case arms
# and fails when a mapped vendor lacks its module.
#
# Test-only overrides: GPU_SYSFS_ROOT (default /sys/bus/pci/devices) and GPU_CHECK_TIMEOUT
# (seconds for each Windows interop call, default 30).

# gpu_vendors_for_profiles CSV: print the GPU vendors the profiles select, comma-separated
# and deduplicated; an empty line when none does.
gpu_vendors_for_profiles() {
  local profile vendor out=","
  local -a selected=()
  IFS=',' read -r -a selected <<<"$1"
  for profile in "${selected[@]}"; do
    vendor=""
    case "$profile" in
      gpu-nvidia | gpu-cuda) vendor=nvidia ;;
    esac
    [[ -z "$vendor" || "$out" == *",$vendor,"* ]] || out+="$vendor,"
  done
  out="${out#,}"
  printf '%s\n' "${out%,}"
}

# gpu_vendor_name PCI_VENDOR_ID: the vendor's name for a known PCI vendor id (any case),
# otherwise nothing. Lower-cased, the name is the vendor's module name, which is how
# gpu-check tells which display devices a requested vendor covers.
gpu_vendor_name() {
  case "${1,,}" in
    10de) printf 'NVIDIA\n' ;;
    1002) printf 'AMD\n' ;;
    8086) printf 'Intel\n' ;;
  esac
  return 0
}

# gpu_display_devices TARGET: print the machine's display adapters as
# "<4-hex vendor id, lower case><TAB><name>" lines. On failure print the reason on stderr
# and return 1. Nothing is written to stderr on success, so a caller may merge the streams.
gpu_display_devices() {
  case "$1" in
    wsl) gpu_display_devices_wsl ;;
    linux) gpu_display_devices_linux ;;
    *)
      printf 'unknown target %s\n' "$1" >&2
      return 1
      ;;
  esac
}

# Windows PnP through interop: present Display-class devices. Only PCI devices count;
# virtual adapters (ROOT\BasicDisplay\..., SWD\RemoteDisplayEnum\...) are skipped. The
# query runs under timeout because interop can stall.
gpu_display_devices_wsl() {
  local out status=0 line id name
  local re='^[Pp][Cc][Ii]\\[Vv][Ee][Nn]_([0-9A-Fa-f]{4})'
  if ! command -v powershell.exe >/dev/null 2>&1; then
    printf 'powershell.exe is not runnable (WSL interop is off, or the Windows PATH is not kept)\n' >&2
    return 1
  fi
  out="$(timeout "${GPU_CHECK_TIMEOUT:-30}" powershell.exe -NoProfile -NonInteractive -Command "Get-PnpDevice -PresentOnly -Class Display | ForEach-Object { \"\$(\$_.InstanceId)\`t\$(\$_.FriendlyName)\" }" 2>&1 </dev/null)" || status=$?
  if ((status == 124)); then
    printf 'Windows PnP query timed out\n' >&2
    return 1
  fi
  if ((status != 0)); then
    printf 'Windows PnP query failed (status %s): %s\n' "$status" "$out" >&2
    return 1
  fi
  # Exit 0 with nothing at all is a stalled interop channel, not an absent GPU: an empty
  # answer would otherwise filter to "no display devices" and report a stale GPU absent.
  if [[ ! "$out" =~ [^[:space:]] ]]; then
    printf 'Windows PnP query returned nothing\n' >&2
    return 1
  fi
  while IFS= read -r line; do
    line="${line//$'\r'/}"
    [[ "$line" =~ $re ]] || continue
    id="${BASH_REMATCH[1],,}"
    name="${line#*$'\t'}"
    printf '%s\t%s\n' "$id" "$name"
  done <<<"$out"
}

# sysfs: every PCI device whose class starts 0x03 (display controller). The name comes
# from lspci when it is installed; neither target needs an extra package.
gpu_display_devices_linux() {
  local root="${GPU_SYSFS_ROOT:-/sys/bus/pci/devices}" dir class vendor device slot name
  if [[ ! -d "$root" ]]; then
    printf 'cannot read %s\n' "$root" >&2
    return 1
  fi
  for dir in "$root"/*/; do
    [[ -r "${dir}class" && -r "${dir}vendor" && -r "${dir}device" ]] || continue
    class="$(<"${dir}class")"
    [[ "$class" == 0x03* ]] || continue
    vendor="$(<"${dir}vendor")"
    vendor="${vendor#0x}"
    vendor="${vendor,,}"
    device="$(<"${dir}device")"
    device="${device#0x}"
    device="${device,,}"
    slot="${dir%/}"
    slot="${slot##*/}"
    name=""
    if command -v lspci >/dev/null 2>&1; then
      name="$(lspci -s "$slot" 2>/dev/null)" || name=""
      name="${name%%$'\n'*}"
      # "01:00.0 VGA compatible controller: NVIDIA Corporation ..." -> after the class.
      if [[ "$name" == *': '* ]]; then
        name="${name#*: }"
      else
        name=""
      fi
    fi
    [[ -n "$name" ]] || name="PCI device $vendor:$device"
    printf '%s\t%s\n' "$vendor" "$name"
  done
}
