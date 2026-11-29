#!/usr/bin/env bash
# Shared helpers for the repository's scripts. Sourced, never run.
#
# This file is parsed by whatever bash starts script/test, including macOS's 3.2,
# so that require_bash5 can refuse cleanly instead of dying on a parse error. Keep
# the syntax here to what bash 3.2 can read; the rest of the repository needs bash 5.

set -Eeuo pipefail
IFS=$'\n\t'

# C_BOLD is part of the palette this library publishes to sourcing scripts even
# though nothing in this file uses it.
# shellcheck disable=SC2034
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'
  C_BLUE=$'\033[34m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
  C_BOLD=$'\033[1m'
else
  C_RESET=""
  C_BLUE=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
  C_BOLD=""
fi

log() { printf '%s[INFO]%s %s\n' "$C_BLUE" "$C_RESET" "$*"; }
success() { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die() {
  printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2
  exit 1
}
command_exists() { command -v "$1" >/dev/null 2>&1; }

# Refuse to continue under bash older than 5. The repository's scripts rely on bash 5
# features and its tests do not port the Mac's bash 3.2 compatibility checks.
require_bash5() {
  ((BASH_VERSINFO[0] >= 5)) || die "bash 5 or newer is required (this is ${BASH_VERSION})."
}

# Reject a missing value, and an option swallowed as the value: `--profiles --shell fish`
# would otherwise set the profile list to "--shell" and fail later on "fish", sending
# you looking in the wrong place.
require_value() {
  local flag="$1" value="${2-}"
  [[ -n "$value" ]] || die "$flag requires a value."
  [[ "$value" != --* ]] ||
    die "$flag requires a value, but got the option '$value'."
}

# Ask a yes/no question. ASSUME_YES=1 answers yes; with no terminal on stdin the
# answer is no, because silence must never be consent.
confirm() {
  local prompt="$1" answer
  if [[ "${ASSUME_YES:-0}" == "1" ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    warn "Not asking '$prompt' because there is no terminal on stdin; assuming no.
Set ASSUME_YES=1 to answer yes without a prompt."
    return 1
  fi
  read -r -p "$prompt [y/N] " answer
  [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# Copy PATH to PATH.backup.<UTC timestamp> and print the backup path. Nothing to
# back up is not an error and prints nothing.
backup_file() {
  local path="$1" backup
  [[ -e "$path" || -L "$path" ]] || return 0
  backup="${path}.backup.$(date -u +%Y%m%dT%H%M%SZ)"
  cp -R "$path" "$backup"
  printf '%s\n' "$backup"
}

# Write stdin to PATH atomically: a temp file in the same directory (so mv is a rename
# on one filesystem), then mv. A failed writer leaves the original untouched.
atomic_write() {
  local path="$1" tmp
  mkdir -p "$(dirname "$path")"
  tmp="$(mktemp "$path.XXXXXX")"
  # shellcheck disable=SC2064  # expand $tmp now: the trap must remove this file
  trap "rm -f '$tmp'" RETURN
  cat >"$tmp"
  mv "$tmp" "$path"
}

# --- Platform detection and preflight guards -------------------------------------
# The file paths below are overridable so tests can point them at fixtures.

# Print "wsl" when the kernel reports Microsoft's build or WSL_DISTRO_NAME is set,
# otherwise "linux".
detect_target() {
  local file="${KERNEL_OSRELEASE_FILE:-/proc/sys/kernel/osrelease}" release=""
  [[ -r "$file" ]] && release="$(cat "$file")"
  shopt -s nocasematch
  if [[ "$release" == *microsoft* || -n "${WSL_DISTRO_NAME:-}" ]]; then
    shopt -u nocasematch
    printf 'wsl\n'
  else
    shopt -u nocasematch
    printf 'linux\n'
  fi
}

# Die unless the detected target is EXPECTED (wsl or linux).
require_target() {
  local expected="$1" actual
  actual="$(detect_target)"
  [[ "$expected" == "$actual" ]] ||
    die "Requested --target $expected but this machine is $actual."
}

# Only Ubuntu 26.04 is supported. os-release is sourced in a subshell, not grepped.
require_supported_ubuntu() {
  local file="${OS_RELEASE_FILE:-/etc/os-release}" found
  [[ -r "$file" ]] || die "Cannot read $file; only Ubuntu 26.04 is supported."
  found="$(
    ID="" VERSION_ID=""
    # shellcheck disable=SC1090  # the path is deliberately variable
    . "$file"
    printf '%s %s' "${ID:-unknown}" "${VERSION_ID:-unknown}"
  )"
  [[ "$found" == "ubuntu 26.04" ]] ||
    die "Only Ubuntu 26.04 is supported; found: $found."
}

require_x86_64() {
  local arch="${UNAME_M:-$(uname -m)}"
  [[ "$arch" == "x86_64" ]] || die "Only x86_64 is supported; found: $arch."
}

# Returns 0 when running as root. Separate so tests can stub it (EUID is readonly).
is_root() { [[ "${EUID}" -eq 0 ]]; }

require_not_root() {
  if is_root; then
    die "Run as your normal user; the scripts call sudo themselves."
  fi
}

# Print any .git directories under MNT_ROOT/* (default /mnt, the Windows drives under
# WSL) to depth 4. Repos on /mnt are slow and have the wrong permissions and line
# endings; verify reports them. One repository is exempt: the companion Windows host
# repository (origin ending in /setup-dev-win), which runs from Windows and must live
# there (ADR-012). Its origin is read from the config file, not with git, so a
# checkout owned by another user ("dubious ownership") cannot hide or break the check.
repos_under_mnt() {
  local root="${MNT_ROOT:-/mnt}" dir gitdir origin
  for dir in "$root"/*; do
    [[ -d "$dir" ]] || continue
    while IFS= read -r gitdir; do
      origin="$(git config --file "$gitdir/config" --get remote.origin.url 2>/dev/null || true)"
      origin="${origin%/}"
      origin="${origin%.git}"
      [[ "$origin" == */setup-dev-win ]] && continue
      printf '%s\n' "$gitdir"
    done < <(find "$dir" -maxdepth 4 -type d -name .git 2>/dev/null || true)
  done
}

# --- Homebrew on Linux -------------------------------------------------------------
# The default prefix is the one Homebrew's bottles are built for. Overridable so tests
# can point at a temporary directory.
BREW_PREFIX="${BREW_PREFIX:-/home/linuxbrew/.linuxbrew}"

# Put Homebrew on PATH for this process. Returns 1 when it is not installed.
activate_homebrew() {
  [[ -x "$BREW_PREFIX/bin/brew" ]] || return 1
  # eval is vendor shell initialisation: `brew shellenv` prints export statements.
  eval "$("$BREW_PREFIX/bin/brew" shellenv)"
}

# Where script/render-brewfile writes by default and script/packages reads from, so
# the location has one definition.
default_brewfile_path() {
  printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/setup-dev-linux-wsl/Brewfile"
}

# --- chezmoi data ------------------------------------------------------------------
# Once a chezmoi config exists it is the record of what this machine was set up with:
# the template's prompt*Once functions return the stored value and ignore flags. So
# bootstrap and verify read it rather than guess.
# login_shell_action SELECTED: print the one command that makes SELECTED the account
# login shell, or nothing when it already is. Prints, never runs: the repository never
# changes the login shell (ADR-007). zsh is Ubuntu's /usr/bin/zsh, already listed in
# /etc/shells; a Homebrew shell (fish) is not, and chsh refuses an unlisted shell, so
# that case prints the /etc/shells line first. LOGIN_SHELL_OVERRIDE stubs the account
# database for tests; it is unset in real use.
login_shell_action() {
  local selected="$1" current path
  current="${LOGIN_SHELL_OVERRIDE:-}"
  [[ -n "$current" ]] || current="$(getent passwd "$(id -un)" | cut -d: -f7 || true)"
  if [[ -z "$current" ]]; then
    warn "Could not read the account login shell."
    return 0
  fi
  [[ "$(basename "$current")" != "$selected" ]] || return 0
  case "$selected" in
    zsh) path=/usr/bin/zsh ;;
    *) path="$(command -v "$selected" 2>/dev/null || true)" ;;
  esac
  if [[ -z "$path" ]]; then
    warn "$selected is not on PATH; check that its profile fragment installed."
    return 0
  fi
  printf '%s[ACTION]%s Login shell is %s, so new terminals open without your %s setup (no Homebrew on PATH). Run once, then log out and back in:\n' \
    "$C_YELLOW" "$C_RESET" "$current" "$selected"
  [[ "$path" == /usr/bin/* ]] || printf '  echo %s | sudo tee -a /etc/shells\n' "$path"
  printf '  chsh -s %s\n' "$path"
}

chezmoi_config_path() {
  printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi/chezmoi.toml"
}

# chezmoi_data TEMPLATE_EXPR: print the expression's value from the chezmoi data, e.g.
# chezmoi_data '.shell' or chezmoi_data '.profiles | join ","'. Fails when chezmoi
# is missing or the key is absent.
chezmoi_data() {
  command_exists chezmoi || return 1
  chezmoi execute-template "{{ $1 }}"
}

# --- The docker group ----------------------------------------------------------------
# script/docker-setup adds the operator to the docker group, but a running process keeps
# the groups it started with, so the first bootstrap cannot use the membership it just
# granted. These two helpers bridge that first session.

# docker_group_state [USER]: print "active" when this process already has the docker
# group, "pending" when USER (default: the current user) is a member but this process
# predates it, "absent" otherwise. Always returns 0.
docker_group_state() {
  local user="${1:-}" members
  [[ -n "$user" ]] || user="$(id -un)"
  if [[ " $(id -nG 2>/dev/null || true) " == *" docker "* ]]; then
    printf 'active\n'
    return 0
  fi
  members="$(getent group docker 2>/dev/null | cut -d: -f4 || true)"
  if [[ ",$members," == *",$user,"* ]]; then
    printf 'pending\n'
  else
    printf 'absent\n'
  fi
  return 0
}

# docker_group_run CMD [ARG...]: run CMD with the docker group. "active" runs it as is;
# "pending" runs it as `sudo -u <self> -g docker -- CMD...`, adding -n when
# DOCKER_GROUP_NONINTERACTIVE=1 so it fails rather than prompts; "absent" refuses.
# Pass CMD as an absolute path when it comes from Homebrew (resolve it with
# `command -v`): sudo searches its own secure_path, which has no Homebrew.
#
# Why not sg or newgrp: Ubuntu 26.04 ships neither (its login package comes from
# util-linux; probe of 2026-11-29). `sudo -u <self> -g <group>` works on its sudo-rs
# 0.2.13 (`id` showed the group as primary) and keeps the operator's HOME, which matters
# because buildx records builders under ~/.docker/buildx. `sudo docker` would run as root
# and record the builder in root's home, so it is never used.
docker_group_run() {
  local user state
  user="$(id -un)"
  state="$(docker_group_state "$user")"
  case "$state" in
    active) "$@" ;;
    pending)
      if [[ "${DOCKER_GROUP_NONINTERACTIVE:-0}" == "1" ]]; then
        sudo -n -u "$user" -g docker -- "$@"
      else
        sudo -u "$user" -g docker -- "$@"
      fi
      ;;
    *)
      printf '%s is not in the docker group; run ./bootstrap apply.\n' "$user" >&2
      return 1
      ;;
  esac
}

# docker_usable: the CLI can reach the daemon and has compose and buildx, as the invoking
# user. Runs through docker_group_run with DOCKER_GROUP_NONINTERACTIVE=1, so a group that
# is only pending is still exercised. When sudo refuses to run without a password the
# check is reported as not made rather than failed: a verify run from a new session has
# the group active and needs no sudo at all.
docker_usable() {
  local docker_bin state sub words
  docker_bin="$(command -v docker)" || {
    printf 'docker is not installed.\n' >&2
    return 1
  }
  state="$(docker_group_state)"
  [[ "$state" != pending ]] || printf 'docker group membership is pending; it takes effect in the next session.\n'
  # IFS is newline and tab here, so each subcommand is spelled as its own words.
  for sub in "info" "compose version" "buildx version"; do
    IFS=" " read -r -a words <<<"$sub"
    if ! DOCKER_GROUP_NONINTERACTIVE=1 docker_group_run "$docker_bin" "${words[@]}" >/dev/null 2>&1; then
      if [[ "$state" == pending ]] && ! sudo -n true 2>/dev/null; then
        printf 'not checked: needs sudo (run verify from a new session)\n'
        return 0
      fi
      # shellcheck disable=SC2016 # backticks are literal text
      printf '`docker %s` failed for %s.\n' "$sub" "$(id -un)" >&2
      return 1
    fi
  done
}

# single_container_runtime: on WSL, exactly one container runtime may be in play. Docker
# Desktop's WSL integration, a remote DOCKER_HOST, a non-default docker context or running
# WSL-native (wslc) containers each make `docker` and the substrate describe only one of
# two runtimes. wslc ships with WSL 3, so its presence is normal; only running containers
# count, and a timeout or error from it is logged, not failed.
single_container_runtime() {
  local marker="${DOCKER_DESKTOP_MARKER:-/mnt/wsl/docker-desktop}"
  local wslc="${WSLC_EXE:-/mnt/c/Program Files/WSL/wslc.exe}"
  local problems=() ctx running rc=0
  [[ ! -e "$marker" ]] || problems+=("Docker Desktop's WSL integration ($marker exists)")
  if [[ -n "${DOCKER_HOST:-}" && "$DOCKER_HOST" != unix:///var/run/docker.sock ]]; then
    problems+=("DOCKER_HOST=$DOCKER_HOST")
  fi
  if command -v docker >/dev/null 2>&1; then
    ctx="$(docker context show 2>/dev/null || true)"
    [[ -z "$ctx" || "$ctx" == default ]] || problems+=("docker context '$ctx'")
  fi
  if [[ -x "$wslc" ]]; then
    running="$(timeout 15 "$wslc" list --quiet 2>/dev/null)" || rc=$?
    if ((rc != 0)); then
      printf 'wslc.exe list did not answer (status %s); WSL containers not checked.\n' "$rc"
    elif [[ -n "${running//[[:space:]]/}" ]]; then
      problems+=("running wslc containers (see \`wslc.exe list\`; stop them with \`wslc.exe stop\`)")
    fi
  else
    printf 'wslc.exe not found or not executable at %s; WSL containers not checked.\n' "$wslc"
  fi
  ((${#problems[@]} == 0)) && return 0
  printf 'a second container runtime is in play:\n'
  printf '  - %s\n' "${problems[@]}"
  # shellcheck disable=SC2016 # backticks are literal text
  printf 'Two runtimes make `docker` and the substrate report only one of them; use one.\n'
  return 1
}

# windows_claude_policy_info: on WSL, Claude Code inherits the Windows managed policy when
# that file says "wslInheritsWindowsSettings": true (setup-dev-win installs it). Prints one
# INFO line either way and never fails: the file is root-owned on the Windows side and
# this distro cannot repair it.
windows_claude_policy_info() {
  local file="${WINDOWS_CLAUDE_POLICY:-/mnt/c/Program Files/ClaudeCode/managed-settings.json}"
  # Top level only, last duplicate wins (json.load); unreadable or malformed counts as absent.
  if [[ -r "$file" ]] && command_exists python3 &&
    python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("wslInheritsWindowsSettings") is True else 1)' "$file" 2>/dev/null; then
    log "Windows Claude Code policy: in place; Claude Code in this distro follows it."
  else
    log "Windows Claude Code policy: not found; Claude Code in this distro uses /etc/claude-code, which root here can change. Run setup-dev-win's dotfiles stage."
  fi
  return 0
}

# docker_substrate_verify SCRIPT PROFILES: run `SCRIPT --profiles PROFILES --verify`, but
# report "not checked" and pass when the docker group is only pending and sudo would need
# a password (the same rule as docker_usable); verify never prompts.
docker_substrate_verify() {
  local script="$1" profiles="$2"
  if [[ "$(docker_group_state)" == pending ]] && ! sudo -n true 2>/dev/null; then
    printf 'not checked: needs sudo (run verify from a new session)\n'
    return 0
  fi
  DOCKER_GROUP_NONINTERACTIVE=1 "$script" --profiles "$profiles" --verify
}
