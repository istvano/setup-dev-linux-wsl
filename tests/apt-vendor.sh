#!/usr/bin/env bash
# script/apt-vendor and the vendor repository catalogue. Behaviour runs against fakes
# (sudo, apt-get, gpg, dpkg-query) on PATH and a temporary /etc/apt, so it needs
# neither root nor Debian. Only the committed-key fingerprint test needs a real gpg.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$ROOT/tests/lib.sh"

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

# The fingerprints are written out here, independently of apt/vendor.list, so editing
# a key file or the catalogue alone cannot make the test agree with itself.
declare -A FPR=(
  [docker]=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
  [microsoft]=BC528686B50D79E339D3721CEB3E94ADBE1229CF
  ["google-cloud"]=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
  ["nvidia-container-toolkit"]=C95B321B61E88C1809C4F759DDCAE044F796ECB0
  [anthropic]=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
  ["nvidia-cuda"]=14BAFBC7562AD710CA04E69905FBB6DA60DF8A40
)
LIST="$ROOT/apt/vendor.list"
SCRIPT="$ROOT/script/apt-vendor"

[[ -f "$LIST" ]] || fail "Missing apt/vendor.list"
[[ -x "$SCRIPT" ]] || fail "script/apt-vendor is missing or not executable"

# --- Static: the catalogue.
ids=()
while IFS= read -r line; do
  [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
  IFS=$' \t' read -r id profile target uri suite comps key fpr packages extra <<<"$line"
  [[ -n "$packages" && -z "$extra" ]] || fail "apt/vendor.list needs exactly nine columns: $line"
  [[ "$id" =~ ^[a-z0-9-]+$ && "$profile" =~ ^[a-z0-9-]+$ ]] || fail "Bad id or profile: $line"
  [[ "$target" == both || "$target" == linux || "$target" == wsl ]] || fail "Bad target: $line"
  [[ "$uri" == https://* && "$uri" != */ ]] || fail "uri must be https without a trailing slash: $line"
  [[ "$suite" =~ ^(@codename|/|[a-z0-9._-]+)$ ]] || fail "Bad suite: $line"
  [[ ("$suite" == / && "$comps" == -) || ("$suite" != / && "$comps" != -) ]] ||
    fail "A flat repository (suite /) has no components, any other has some: $line"
  [[ "${FPR[$key]:-}" == "$fpr" ]] || fail "apt/vendor.list fingerprint for key $key is not the expected constant"
  [[ -f "$ROOT/apt/keys/$key.asc" ]] || fail "Missing apt/keys/$key.asc"
  ids+=("$id")
done <"$LIST"
for id in docker azure-cli google-cloud-cli nvidia-container-toolkit nvidia-cuda anthropic; do
  [[ " ${ids[*]} " == *" $id "* ]] || fail "apt/vendor.list has no repository $id"
done
[[ "${#ids[@]}" -eq 6 ]] || fail "apt/vendor.list should list exactly six repositories, has ${#ids[@]}"

# No trust shortcuts, no keys from the network at install time, no download-and-run.
refute_match 'apt-key|trusted=yes|allow-insecure|curl|wget|\| *(ba)?sh' "$SCRIPT"
refute_match 'apt-key|trusted=yes' "$LIST"

# --- Committed keys: each fingerprint equals the constant (real gpg).
if command -v gpg >/dev/null 2>&1; then
  for key in "${!FPR[@]}"; do
    got="$(gpg --show-keys --with-colons "$ROOT/apt/keys/$key.asc" | awk -F: '/^pub/ { p = 1; next } p && /^fpr/ { print $10; p = 0 }')"
    [[ "$got" == "${FPR[$key]}" ]] || fail "apt/keys/$key.asc fingerprint is $got, expected ${FPR[$key]}"
  done
elif [[ "${REQUIRE_LINTERS:-0}" == 1 ]]; then
  fail "gpg is missing and REQUIRE_LINTERS=1: cannot check the committed key fingerprints"
else
  echo 'SKIP: gpg not found; committed key fingerprints not checked'
fi

# --- Behaviour, against fakes.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bin="$tmp/bin"
mkdir -p "$bin"

# sudo: log the call, then run it (the temporary directories are writable).
cat >"$bin/sudo" <<'FAKE'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$FAKE_LOG"
exec "$@"
FAKE
# apt-get: log; an install marks its packages installed for the fake dpkg-query.
cat >"$bin/apt-get" <<'FAKE'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >>"$FAKE_LOG"
while [[ "${1:-}" == -o ]]; do shift 2; done
if [[ "${1:-}" == install ]]; then
  shift
  for arg in "$@"; do [[ "$arg" == -* ]] || printf '%s\n' "$arg" >>"$FAKE_INSTALLED"; done
fi
FAKE
# gpg --show-keys --with-colons FILE: the "key" is its own fingerprint, so a test makes
# a mismatch by editing the file. A subkey fingerprint follows, which must be ignored.
cat >"$bin/gpg" <<'FAKE'
#!/usr/bin/env bash
file="${*: -1}"
# One pub record per non-blank line of the file, so a test can put two keys in one file.
while IFS= read -r fpr; do
  [[ -n "${fpr// /}" ]] || continue
  printf 'pub:-:4096:1:ABCDEF:1::-:::scESC::::::23::0:\nfpr:::::::::%s:\nsub:-:4096:1:123456:1::::::e::::::23:\nfpr:::::::::0000000000000000000000000000000000000000:\n' "$fpr"
done <"$file"
FAKE
# dpkg: only the native architecture is asked for.
cat >"$bin/dpkg" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == --print-architecture ]] || exit 2
printf 'amd64\n'
FAKE
chmod +x "$bin/dpkg"

cat >"$bin/dpkg-query" <<'FAKE'
#!/usr/bin/env bash
pkg="${*: -1}"
if grep -qx -- "$pkg" "$FAKE_INSTALLED" 2>/dev/null; then printf 'install ok installed'; else exit 1; fi
FAKE
chmod +x "$bin"/*

fresh() {
  rm -rf "${tmp:?}/root" "$tmp/fake.log" "$tmp/installed"
  mkdir -p "$tmp/root/sources.list.d" "$tmp/root/keys-src"
  : >"$tmp/fake.log"
  : >"$tmp/installed"
  printf 'ID=ubuntu\nVERSION_ID="26.04"\nVERSION_CODENAME=resolute\n' >"$tmp/root/os-release"
  for key in "${!FPR[@]}"; do printf '%s\n' "${FPR[$key]}" >"$tmp/root/keys-src/$key.asc"; done
}
run_vendor() {
  STATUS=0
  OUT="$(
    PATH="$bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_INSTALLED="$tmp/installed" \
      OS_RELEASE_FILE="$tmp/root/os-release" APT_VENDOR_KEYS="$tmp/root/keys-src" \
      APT_KEYRING_DIR="$tmp/root/keyrings" APT_SOURCES_DIR="$tmp/root/sources.list.d" \
      APT_SOURCES_LIST="$tmp/root/sources.list" APT_PREFERENCES_DIR="$tmp/root/preferences.d" "$SCRIPT" "$@" 2>&1
  )" || STATUS=$?
}
sudo_calls() { grep -c . "$tmp/fake.log" || true; }
written() { find "$tmp/root/sources.list.d" "$tmp/root/keyrings" "$tmp/root/preferences.d" -type f 2>/dev/null | wc -l | tr -d ' '; }

# Usage errors exit 1 and change nothing.
for args in '' '--bogus' '--profiles dev' '--target linux' '--profiles dev --target mac' '--profiles --target linux'; do
  fresh
  # shellcheck disable=SC2086  # deliberate split of the argument string
  run_vendor $args
  [[ "$STATUS" -eq 1 ]] || fail "apt-vendor '$args' should exit 1, got $STATUS"
  [[ "$(sudo_calls)" -eq 0 ]] || fail "apt-vendor '$args' must not call sudo"
done

# Profiles with no vendor repository: nothing to do, nothing touched.
fresh
run_vendor --profiles core,dev --target linux
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 && "$(written)" -eq 0 ]] || fail "no vendor profile selected should do nothing: $OUT"

# docker on linux: the rendered source, the keyring, then update and install.
fresh
run_vendor --profiles core,runtime-docker --target linux
[[ "$STATUS" -eq 0 ]] || fail "docker install failed ($STATUS): $OUT"
src="$tmp/root/sources.list.d/docker.sources"
[[ -f "$src" ]] || fail "docker.sources was not written"
for expected in 'Types: deb' 'URIs: https://download.docker.com/linux/ubuntu' 'Suites: resolute' \
  'Components: stable' 'Architectures: amd64' "Signed-By: $tmp/root/keyrings/docker.asc"; do
  grep -qxF -- "$expected" "$src" || fail "docker.sources lacks the line: $expected"$'\n'"$(cat "$src")"
done
cmp -s "$tmp/root/keys-src/docker.asc" "$tmp/root/keyrings/docker.asc" || fail "the docker key was not installed"
[[ "$(sed -n 1p "$src")" == '# Managed by'* ]] || fail "docker.sources lacks the managed-by header"
grep -qx 'apt-get -o DPkg::Lock::Timeout=600 update' "$tmp/fake.log" || fail "apt-get update (with the lock timeout) was not run: $(cat "$tmp/fake.log")"
grep -q 'apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin' "$tmp/fake.log" ||
  fail "docker packages were not installed: $(cat "$tmp/fake.log")"
refute_match 'cloud-sdk|nvidia|resolute stable' "$tmp/root/sources.list.d"

# Idempotent: a second run writes and installs nothing.
: >"$tmp/fake.log"
run_vendor --profiles core,runtime-docker --target linux
[[ "$STATUS" -eq 0 ]] || fail "second run failed: $OUT"
[[ "$(sudo_calls)" -eq 0 ]] || fail "second run should not call sudo: $(cat "$tmp/fake.log")"
run_vendor --profiles core,runtime-docker --target linux --check
[[ "$STATUS" -eq 0 ]] || fail "--check after install should pass: $OUT"

# Only the selected profiles and the current target are written.
fresh
run_vendor --profiles cloud-azure,cloud-gcp,ai-agents --target wsl
[[ "$STATUS" -eq 0 ]] || fail "wsl run failed: $OUT"
for id in azure-cli google-cloud-cli anthropic; do
  [[ -f "$tmp/root/sources.list.d/$id.sources" ]] || fail "$id.sources missing"
done
[[ ! -e "$tmp/root/sources.list.d/docker.sources" && ! -e "$tmp/root/sources.list.d/nvidia-container-toolkit.sources" ]] ||
  fail "unselected repositories were written"
grep -qxF 'Suites: resolute' "$tmp/root/sources.list.d/azure-cli.sources" || fail "azure-cli should use the codename suite"
grep -qxF 'Suites: cloud-sdk' "$tmp/root/sources.list.d/google-cloud-cli.sources" || fail "gcloud suite is literal"
grep -qxF 'Suites: stable' "$tmp/root/sources.list.d/anthropic.sources" || fail "anthropic suite is literal"
# One keyring per vendor, named by key: the host can reuse the anthropic one.
[[ -f "$tmp/root/keyrings/anthropic.asc" && -f "$tmp/root/keyrings/google-cloud.asc" && -f "$tmp/root/keyrings/microsoft.asc" ]] ||
  fail "keyrings are named by vendor key"
# The NVIDIA Container Toolkit repository is written on wsl as well (L4).
fresh
run_vendor --profiles gpu-nvidia --target wsl
[[ "$STATUS" -eq 0 && -f "$tmp/root/sources.list.d/nvidia-container-toolkit.sources" ]] || fail "nvidia-container-toolkit must be written on wsl: $OUT"
[[ ! -e "$tmp/root/preferences.d/nvidia-container-toolkit.pref" ]] || fail "a repository without apt/preferences/<id>.pref gets no pin"
# gpu-cuda: the repository, its driver-blocking pin (exact committed content, installed
# before any package), and nothing changes on a second apply.
fresh
run_vendor --profiles gpu-cuda --target wsl
[[ "$STATUS" -eq 0 ]] || fail "gpu-cuda run failed: $OUT"
src="$tmp/root/sources.list.d/nvidia-cuda.sources"
[[ -f "$src" ]] || fail "nvidia-cuda.sources was not written"
grep -qxF 'URIs: https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2604/x86_64' "$src" || fail "cuda URI wrong"
grep -qxF 'Suites: /' "$src" || fail "the cuda repository is flat"
pref="$tmp/root/preferences.d/nvidia-cuda.pref"
cmp -s "$ROOT/apt/preferences/nvidia-cuda.pref" "$pref" || fail "nvidia-cuda.pref is missing or differs from apt/preferences/nvidia-cuda.pref"
[[ "$(stat -c %a "$pref" 2>/dev/null || stat -f %Lp "$pref")" == 644 ]] || fail "the pin must be 0644"
pref_line="$(grep -n 'install .*nvidia-cuda\.pref' "$tmp/fake.log" | head -n1 | cut -d: -f1)"
inst_line="$(grep -n 'apt-get .*install' "$tmp/fake.log" | head -n1 | cut -d: -f1)"
[[ -n "$pref_line" && -n "$inst_line" && "$pref_line" -lt "$inst_line" ]] || fail "the pin must be installed before apt-get install: $(cat "$tmp/fake.log")"
grep -q 'apt-get -o DPkg::Lock::Timeout=600 install .* cuda-toolkit' "$tmp/fake.log" || fail "cuda-toolkit was not installed"
: >"$tmp/fake.log"
run_vendor --profiles gpu-cuda --target wsl
[[ "$STATUS" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "a second gpu-cuda apply must change nothing: $OUT $(cat "$tmp/fake.log")"
run_vendor --profiles gpu-cuda --target wsl --check
[[ "$STATUS" -eq 0 ]] || fail "--check after a gpu-cuda apply should pass: $OUT"
rm -f "$pref"
run_vendor --profiles gpu-cuda --target wsl --check
[[ "$STATUS" -eq 1 && "$OUT" == *nvidia-cuda.pref* ]] || fail "--check must report the missing pin: $OUT"
printf 'x\n' >"$pref"
run_vendor --profiles gpu-cuda --target wsl --check
[[ "$STATUS" -eq 1 && "$OUT" == *nvidia-cuda.pref* ]] || fail "--check must report a differing pin: $OUT"
# Docker Engine is installed inside WSL, so its repository is written there too.
fresh
run_vendor --profiles runtime-docker --target wsl
[[ "$STATUS" -eq 0 && -f "$tmp/root/sources.list.d/docker.sources" ]] || fail "docker must be written on wsl: $OUT"

# A flat repository: Suites "/" and no Components line.
fresh
run_vendor --profiles gpu-nvidia --target linux
[[ "$STATUS" -eq 0 ]] || fail "nvidia run failed: $OUT"
src="$tmp/root/sources.list.d/nvidia-container-toolkit.sources"
grep -qxF 'URIs: https://nvidia.github.io/libnvidia-container/stable/deb/amd64' "$src" || fail "nvidia URI wrong"
grep -qxF 'Suites: /' "$src" || fail "a flat repository has Suites: /"
refute_match '^Components:' "$src"

# A key that is not the committed fingerprint is refused before anything is written.
fresh
printf '%s\n' 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' >"$tmp/root/keys-src/docker.asc"
run_vendor --profiles runtime-docker,cloud-azure --target linux
[[ "$STATUS" -ne 0 ]] || fail "a wrong fingerprint should fail"
[[ "$OUT" == *docker* && "$OUT" == *ingerprint* ]] || fail "the message should name the key and the fingerprint: $OUT"
[[ "$(written)" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "nothing may be written before the fingerprint passes (azure-cli's key was fine, docker's was not)"

# A file that holds the expected key plus a second one is refused too: the whole file
# becomes the keyring, so APT would trust a repository signed by either.
fresh
printf '%s\n%s\n' "${FPR[docker]}" "${FPR[microsoft]}" >"$tmp/root/keys-src/docker.asc"
run_vendor --profiles runtime-docker --target linux
[[ "$STATUS" -ne 0 && "$OUT" == *docker* && "$OUT" == *ingerprint* ]] || fail "a key file with two keys should be refused: $OUT"
[[ "$(written)" -eq 0 && "$(sudo_calls)" -eq 0 ]] || fail "nothing may be written for a two-key file"

# An existing source for the same URI with another Signed-By stops the run, naming the
# file, before any write: APT refuses every source when one URI has two Signed-By values.
fresh
printf 'deb [arch=amd64 signed-by=/usr/share/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu resolute stable\n' \
  >"$tmp/root/sources.list.d/docker-vendor.list"
run_vendor --profiles runtime-docker --target linux
[[ "$STATUS" -ne 0 ]] || fail "a conflicting .list source should fail"
[[ "$OUT" == *docker-vendor.list* ]] || fail "the message should name the conflicting file: $OUT"
[[ "$(written)" -eq 1 && "$(sudo_calls)" -eq 0 ]] || fail "nothing may be written on a conflict"

fresh
printf 'Types: deb\nURIs: https://packages.microsoft.com/repos/azure-cli/\nSuites: resolute\nComponents: main\nSigned-By: /etc/apt/keyrings/microsoft.gpg\n' \
  >"$tmp/root/sources.list.d/microsoft-azure.sources"
run_vendor --profiles cloud-azure --target linux
[[ "$STATUS" -ne 0 && "$OUT" == *microsoft-azure.sources* && "$(sudo_calls)" -eq 0 ]] ||
  fail "a conflicting deb822 source (trailing slash) should stop the run naming its file: $OUT"

# The same URI in a legacy sources.list with no signed-by also conflicts.
fresh
printf 'deb https://downloads.claude.ai/claude-code/apt/stable stable main\n' >"$tmp/root/sources.list"
run_vendor --profiles ai-agents --target linux
[[ "$STATUS" -ne 0 && "$OUT" == *sources.list* && "$(sudo_calls)" -eq 0 ]] || fail "a conflicting sources.list entry should stop the run: $OUT"

# The same URI with the same Signed-By in another file does not conflict.
fresh
mkdir -p "$tmp/root/keyrings"
printf 'deb [signed-by=%s] https://downloads.claude.ai/claude-code/apt/stable stable main\n' "$tmp/root/keyrings/anthropic.asc" \
  >"$tmp/root/sources.list.d/claude-code.list"
run_vendor --profiles ai-agents --target linux
[[ "$STATUS" -eq 0 ]] || fail "the same Signed-By should not conflict: $OUT"

# An unmanaged file at our own path with another Signed-By is a conflict too (it is
# the vendor's own instruction file, not ours to overwrite); our own managed file is.
fresh
printf 'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: resolute\nComponents: stable\nSigned-By: /usr/share/keyrings/docker.asc\n' \
  >"$tmp/root/sources.list.d/docker.sources"
run_vendor --profiles runtime-docker --target linux
[[ "$STATUS" -ne 0 && "$OUT" == *docker.sources* && "$(sudo_calls)" -eq 0 ]] || fail "an unmanaged docker.sources with another keyring should stop the run: $OUT"
fresh
run_vendor --profiles runtime-docker --target linux
sed -i.bak 's/^Suites: .*/Suites: noble/' "$tmp/root/sources.list.d/docker.sources"
rm -f "$tmp/root/sources.list.d/docker.sources.bak"
run_vendor --profiles runtime-docker --target linux
[[ "$STATUS" -eq 0 ]] || fail "a drifted managed source should be rewritten: $OUT"
grep -qxF 'Suites: resolute' "$tmp/root/sources.list.d/docker.sources" || fail "the managed source was not rewritten"

# An unmanaged file at our own path is backed up (under a name APT ignores) before it
# is replaced, and the backup keeps its content. Our own managed file needs no backup.
fresh
printf 'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: resolute\nComponents: stable\nSigned-By: %s/docker.asc\n' "$tmp/root/keyrings" \
  >"$tmp/root/sources.list.d/docker.sources"
cp "$tmp/root/sources.list.d/docker.sources" "$tmp/vendor-original"
run_vendor --profiles runtime-docker --target linux
[[ "$STATUS" -eq 0 ]] || fail "an unmanaged docker.sources with our Signed-By should be replaced: $OUT"
[[ "$(sed -n 1p "$tmp/root/sources.list.d/docker.sources")" == '# Managed by'* ]] || fail "the unmanaged docker.sources was not replaced"
bk="$(find "$tmp/root/sources.list.d" -name 'docker.sources.*.bak')"
[[ -n "$bk" && "$(wc -l <<<"$bk" | tr -d ' ')" -eq 1 ]] || fail "expected exactly one docker.sources.<UTC>.bak backup, found: $bk"
cmp -s "$bk" "$tmp/vendor-original" || fail "the backup does not hold the original content"
grep -q "sudo cp -p .*docker.sources" "$tmp/fake.log" || fail "the backup must preserve attributes with cp -p"
[[ "$OUT" == *"Backed up"* ]] || fail "the backup should be logged: $OUT"
# APT only reads *.list and *.sources, and skips a name ending .bak without a notice.
run_vendor --profiles runtime-docker --target linux --check
[[ "$STATUS" -eq 0 ]] || fail "the backup must not be scanned as a source: $OUT"
fresh
run_vendor --profiles runtime-docker --target linux
sed -i.orig 's/^Suites: .*/Suites: noble/' "$tmp/root/sources.list.d/docker.sources"
rm -f "$tmp/root/sources.list.d/docker.sources.orig"
run_vendor --profiles runtime-docker --target linux
[[ -z "$(find "$tmp/root/sources.list.d" -name '*.bak')" ]] || fail "our own managed file must not be backed up"

# An unreadable source file stops the run in both modes: a conflict cannot be ruled out.
# chmod 000 does not block root, so this one case is skipped there.
if [[ "$(id -u)" -ne 0 ]]; then
  fresh
  printf 'deb [signed-by=/x] https://example.invalid/repo stable main\n' >"$tmp/root/sources.list.d/other.list"
  chmod 000 "$tmp/root/sources.list.d/other.list"
  run_vendor --profiles runtime-docker --target linux
  [[ "$STATUS" -ne 0 && "$OUT" == *other.list* && "$OUT" == *"Cannot read"* ]] || fail "an unreadable source should stop the run: $OUT"
  [[ "$(sudo_calls)" -eq 0 && "$(written)" -eq 1 ]] || fail "nothing may be written when a source is unreadable"
  run_vendor --profiles runtime-docker --target linux --check
  [[ "$STATUS" -ne 0 && "$OUT" == *"Cannot read"* ]] || fail "--check should also refuse an unreadable source: $OUT"
  chmod 644 "$tmp/root/sources.list.d/other.list"
else
  echo 'SKIP: running as root; the unreadable-source assertion needs a non-root user'
fi

# --check: reports missing packages and drift, exits 1, never calls sudo or gpg.
fresh
run_vendor --profiles runtime-docker,ai-agents --target linux --check
[[ "$STATUS" -eq 1 ]] || fail "--check on a bare machine should exit 1, got $STATUS"
[[ "$OUT" == *docker-ce* && "$OUT" == *claude-code* ]] || fail "--check should list the missing packages: $OUT"
[[ "$OUT" == *docker.sources* ]] || fail "--check should report the missing source: $OUT"
[[ "$(sudo_calls)" -eq 0 && "$(written)" -eq 0 ]] || fail "--check must not call sudo or write"
# A selected profile on the wrong target is not demanded (no row is target-limited now,
# so a one-off catalogue holds a linux-only row to prove the skip still works).
fresh
printf 'only-linux  gpu-nvidia  linux  https://example.invalid/repo  /  -  docker  %s  somepkg\n' "${FPR[docker]}" >"$tmp/root/list"
STATUS=0
OUT="$(PATH="$bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_INSTALLED="$tmp/installed" APT_VENDOR_LIST="$tmp/root/list" \
  APT_VENDOR_KEYS="$tmp/root/keys-src" APT_KEYRING_DIR="$tmp/root/keyrings" APT_SOURCES_DIR="$tmp/root/sources.list.d" \
  APT_SOURCES_LIST="$tmp/root/sources.list" APT_PREFERENCES_DIR="$tmp/root/preferences.d" "$SCRIPT" --profiles gpu-nvidia --target wsl --check 2>&1)" || STATUS=$?
[[ "$STATUS" -eq 0 ]] || fail "--check must not demand a repository for another target: $OUT"

echo 'apt-vendor tests passed.'
