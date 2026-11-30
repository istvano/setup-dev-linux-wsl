#!/usr/bin/env bash
# script/identity follows the signing method recorded in chezmoi data (R19): ssh gets the
# full check, gpg asserts gpg.format=openpgp and says signing is not exercised, none
# needs only the SSH authentication key. Every case runs under a temporary HOME with its
# own chezmoi config, gitconfig and throwaway key, so the operator's identity is never
# read. A stub `ssh` on PATH makes the informational GitHub check fail fast offline.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"
IDENTITY="$ROOT/script/identity"

if ! command -v chezmoi >/dev/null 2>&1; then
  if [[ "${REQUIRE_CHEZMOI:-0}" == 1 ]]; then
    echo 'chezmoi is required when REQUIRE_CHEZMOI=1.' >&2
    exit 1
  fi
  echo 'SKIP: chezmoi not found; script/identity reads the signing method through it'
  exit 0
fi
command -v ssh-keygen >/dev/null 2>&1 || {
  echo 'ssh-keygen is required to test script/identity.' >&2
  exit 1
}

TMP="$(mktemp -d)"
AGENT_PID=""
trap '[[ -z "$AGENT_PID" ]] || kill "$AGENT_PID" 2>/dev/null || true; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
printf '#!/bin/sh\necho "stub ssh: offline" >&2\nexit 255\n' >"$TMP/bin/ssh"
chmod +x "$TMP/bin/ssh"
# One key for every case: generating is the slow part.
ssh-keygen -q -t ed25519 -N '' -C test@identity -f "$TMP/key" >/dev/null
# One key with a passphrase, for the locked cases.
ssh-keygen -q -t ed25519 -N secret -C test@locked -f "$TMP/lockedkey" >/dev/null
# An ssh-add that reports "no agent" (exit 2), shadowing the real one only in its own dir.
mkdir -p "$TMP/noadd"
printf '#!/bin/sh\nexit 2\n' >"$TMP/noadd/ssh-add"
chmod +x "$TMP/noadd/ssh-add"

# new_home METHOD [with-key|with-locked-key]: a fresh HOME recording METHOD; prints its path.
new_home() {
  local method="$1" home
  home="$(mktemp -d "$TMP/home.XXXXXX")"
  mkdir -p "$home/.config/chezmoi" "$home/.config/git" "$home/.ssh"
  printf '[data]\ngitSigningMethod = "%s"\n' "$method" >"$home/.config/chezmoi/chezmoi.toml"
  if [[ "${2:-}" == with-key ]]; then
    cp "$TMP/key" "$home/.ssh/id_ed25519"
    cp "$TMP/key.pub" "$home/.ssh/id_ed25519.pub"
    chmod 600 "$home/.ssh/id_ed25519"
  elif [[ "${2:-}" == with-locked-key ]]; then
    cp "$TMP/lockedkey" "$home/.ssh/id_ed25519"
    cp "$TMP/lockedkey.pub" "$home/.ssh/id_ed25519.pub"
    chmod 600 "$home/.ssh/id_ed25519"
  fi
  printf '%s\n' "$home"
}
# run_identity HOME: prints combined output; the status is in $rc. No terminal and a
# timeout, so a passphrase prompt fails the test instead of hanging it. The agent is
# NOT inherited: RUN_SOCK (default none) names the one it may see, RUN_PATH_PREFIX
# adds a directory ahead of the stub ssh.
run_identity() {
  rc=0
  local sock_env=(-u SSH_AUTH_SOCK)
  [[ -z "${RUN_SOCK:-}" ]] || sock_env=("SSH_AUTH_SOCK=$RUN_SOCK")
  out="$(env -u XDG_CONFIG_HOME "${sock_env[@]}" HOME="$1" GIT_CONFIG_NOSYSTEM=1 \
    PATH="${RUN_PATH_PREFIX:+$RUN_PATH_PREFIX:}$TMP/bin:$PATH" \
    timeout 20 "$IDENTITY" --check 2>&1 </dev/null)" || rc=$?
}
refute() { # refute DESCRIPTION FRAGMENT
  [[ "$out" != *"$2"* ]] || {
    printf '%s: did not expect "%s" in the output:\n%s\n' "$1" "$2" "$out" >&2
    exit 1
  }
}
expect() { # expect DESCRIPTION WANT_RC FRAGMENT
  local description="$1" want="$2" fragment="$3"
  if [[ "$want" == 0 && "$rc" -ne 0 ]] || [[ "$want" != 0 && "$rc" -eq 0 ]]; then
    printf '%s: expected exit %s, got %s:\n%s\n' "$description" "$want" "$rc" "$out" >&2
    exit 1
  fi
  [[ "$out" == *"$fragment"* ]] || {
    printf '%s: expected "%s" in the output:\n%s\n' "$description" "$fragment" "$out" >&2
    exit 1
  }
}

# --- ssh: the full check, including a signed and verified commit.
h="$(new_home ssh with-key)"
printf 'test@example.invalid %s\n' "$(cat "$TMP/key.pub")" >"$h/.config/git/allowed_signers"
cat >"$h/.gitconfig" <<EOF
[user]
  email = test@example.invalid
  signingkey = ~/.ssh/id_ed25519.pub
[gpg]
  format = ssh
[gpg "ssh"]
  allowedSignersFile = $h/.config/git/allowed_signers
EOF
run_identity "$h"
expect 'ssh, fully configured' 0 'A signed commit was created and verified.'

h="$(new_home ssh with-key)"
printf '[gpg]\n  format = openpgp\n' >"$h/.gitconfig"
run_identity "$h"
expect 'ssh method with gpg.format openpgp' 1 'expected ssh'

# --- gpg: the format is asserted; signing itself is not exercised, and says so.
h="$(new_home gpg with-key)"
printf '[gpg]\n  format = openpgp\n' >"$h/.gitconfig"
run_identity "$h"
expect 'gpg, format openpgp' 0 'gpg signing is not exercised by this check'

h="$(new_home gpg with-key)"
printf '[gpg]\n  format = ssh\n' >"$h/.gitconfig"
run_identity "$h"
expect 'gpg method with gpg.format ssh' 1 'expected openpgp'

# --- none: only the SSH authentication key is required.
h="$(new_home none with-key)"
: >"$h/.gitconfig"
run_identity "$h"
expect 'none, key present' 0 'Identity is complete'

h="$(new_home none)"
: >"$h/.gitconfig"
run_identity "$h"
expect 'none, key missing' 1 'No SSH key'

# --- An unknown method or no record at all fails closed.
h="$(new_home rot13 with-key)"
run_identity "$h"
expect 'unknown signing method' 1 'Unknown gitSigningMethod'

h="$(new_home ssh with-key)"
rm -f "$h/.config/chezmoi/chezmoi.toml"
run_identity "$h"
expect 'no chezmoi config' 1 'gitSigningMethod'

# --- A passphrase key never prompts: identity reports "not checked" instead.
NC_SIGN='not checked: commit signing (the key has a passphrase and no ssh-agent holds it; run ssh-add, then verify again)'
NC_GH='not checked: GitHub authentication (the key has a passphrase and no ssh-agent holds it)'
write_gitconfig() { # write_gitconfig HOME SIGNINGKEY
  cat >"$1/.gitconfig" <<EOF
[user]
  email = test@example.invalid
  signingkey = $2
[gpg]
  format = ssh
[gpg "ssh"]
  allowedSignersFile = $1/.config/git/allowed_signers
EOF
}
locked_home() { # locked_home [SIGNINGKEY]
  local h
  h="$(new_home ssh with-locked-key)"
  printf 'test@example.invalid %s\n' "$(cat "$TMP/lockedkey.pub")" >"$h/.config/git/allowed_signers"
  write_gitconfig "$h" "${1:-~/.ssh/id_ed25519.pub}"
  printf '%s\n' "$h"
}
LITERAL="key::$(cut -d' ' -f1,2 "$TMP/lockedkey.pub")"

h="$(locked_home)"
run_identity "$h"
expect 'locked key, no agent' 0 "$NC_SIGN"
expect 'locked key, no agent: github' 0 "$NC_GH"
refute 'locked key, no agent' '[FAIL]'
refute 'locked key, no agent' 'A signed commit'
refute 'locked key, no agent' 'Signing a commit failed'
refute 'locked key, no agent: enrol warning' 'Could not confirm GitHub'
expect 'locked key, no agent: still complete' 0 'Identity is complete'

RUN_SOCK="$TMP/no-such-agent.sock" run_identity "$h"
expect 'locked key, dead agent socket' 0 "$NC_SIGN"
refute 'locked key, dead agent socket' '[FAIL]'

RUN_PATH_PREFIX="$TMP/noadd" run_identity "$h"
expect 'locked key, ssh-add exits 2' 0 "$NC_SIGN"
refute 'locked key, ssh-add exits 2' '[FAIL]'

# A key:: literal is agent-only: not held means not checked.
h="$(locked_home "$LITERAL")"
run_identity "$h"
expect 'key:: literal, not held' 0 "$NC_SIGN"
refute 'key:: literal, not held' '[FAIL]'

# Held by an agent: the full check runs, no false "not checked".
ASKPASS="$TMP/askpass"
printf '#!/bin/sh\necho secret\n' >"$ASKPASS"
chmod +x "$ASKPASS"
agent_env="$(ssh-agent -s)"
AGENT_PID="$(sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p' <<<"$agent_env")"
AGENT_SOCK="$(sed -n 's/^SSH_AUTH_SOCK=\([^;]*\);.*/\1/p' <<<"$agent_env")"
SSH_AUTH_SOCK="$AGENT_SOCK" SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 \
  ssh-add "$TMP/lockedkey" </dev/null >/dev/null 2>&1

h="$(locked_home)"
RUN_SOCK="$AGENT_SOCK" run_identity "$h"
expect 'locked key, held by agent' 0 'A signed commit was created and verified.'
refute 'locked key, held by agent' 'not checked'

h="$(locked_home "$LITERAL")"
RUN_SOCK="$AGENT_SOCK" run_identity "$h"
expect 'key:: literal, held' 0 'A signed commit was created and verified.'
refute 'key:: literal, held' 'not checked'

# An unlocked key whose signing genuinely fails still fails (signer not allowed).
h="$(new_home ssh with-key)"
printf 'test@example.invalid %s\n' "$(cut -d' ' -f1,2 "$TMP/lockedkey.pub")" >"$h/.config/git/allowed_signers"
# shellcheck disable=SC2088 # git expands the literal ~/ itself
write_gitconfig "$h" '~/.ssh/id_ed25519.pub'
run_identity "$h"
expect 'unlocked key, signer not allowed' 1 'Verifying the signed commit failed'
refute 'unlocked key, signer not allowed' 'not checked'

# The unlocked, unenrolled GitHub path keeps its warning.
h="$(new_home none with-key)"
: >"$h/.gitconfig"
run_identity "$h"
expect 'unlocked key, github offline' 0 'Could not confirm GitHub'

echo 'identity tests passed.'
