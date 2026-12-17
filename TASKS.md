# Tasks

Unfinished work only. Milestone 1 (skeleton, bootstrap, apt base, Homebrew, the
default profiles, mise, chezmoi dotfiles, identity, verify, CI) is built; what it
deferred is listed under "Milestone 1 follow-ups". Later milestones follow the spec's
phasing (section 9).

## Milestone 2

Milestone 2 (L3, ADR-018) is built and was accepted by hand on the operator's `dev`
distro on 2026-11-29: Docker without sudo in a new tab, a two-service `docker compose`,
a published port reached from Windows at `localhost`, a k3d cluster on `k3d-lan` pulling
from `shared-registry`, `./script/verify` all green, `single container runtime` failing
on a running `wslc` container and passing after it was removed, and the buildx builder
record owned by the operator. (The follow-up that verify prompted for the SSH key's
passphrase is closed: `script/identity` reports `not checked:` and never prompts.)

## Milestone 3

- [x] L4: `gpu-check`, `gpu-setup` and the `gpu-cuda` profile (ADR-020, PR #17).
      Accepted on the `dev` distro, 2026-11-30, RTX 4090 in a Razer Core X V2 (OPERATIONS
      acceptance 1-5): verify green with `gpu-nvidia`; `gpu-check --container` present, the
      container sees the same UUID; ollama reports `library=CUDA` on the 4090; eGPU detached
      and WSL restarted gives `absent` with the note and verify green. Not exercised:
      `./bootstrap apply` while detached. Check 5 found that re-attaching while Windows
      runs leaves the GPU absent in Windows itself (no NVIDIA PnP device), so gpu-check
      reports `absent`, not `stale`, and a Windows restart is the recovery; `stale` is
      covered by fixtures only.
- [ ] setup-dev-win's verify reports the NVIDIA driver version (spec 7.2); setup-dev-win's
      TASKS has no such item yet, and this repository cannot see the Windows driver.

## Milestone 5

- [x] L5: the Claude Code managed policy in this distro. Accepted on the `dev` distro,
      2026-11-30: `claude mcp add probe -- npx -y left-pad@1.3.0` is refused with "Cannot
      add MCP server "probe": not allowed by enterprise policy"; `./script/verify` prints
      "Windows Claude Code policy: in place; Claude Code in this distro follows it."; and
      setup-dev-win's `verify.ps1` shows "OK Claude Code managed policy".
- [x] L6 `test-install` (ADR-021). Accepted 2026-12-02 through setup-dev-win's `script\test-vm.ps1`
      on Windows 11 Pro: a throwaway Ubuntu 26.04 VM ran `script/test-install` on `main` (42b54f9),
      both applies, verify and the smoke step (k3d cluster on `k3d-lan`, container on
      `127.0.0.1:8080`), and printed PASS in about 5 minutes 20 seconds; a deliberately broken
      branch ended `FAIL (bootstrap)`; on the `dev` distro `script/test-install` refused (no marker).
- [x] W7a (both repositories): the LM Studio bridge for containers (ADR-024). Accepted on the
      `dev` distro, 2026-12-02: `llm-relay` bound `127.0.0.1`, `172.17.0.1` and `172.30.0.1`;
      `docker run --rm --add-host=host.docker.internal:host-gateway curlimages/curl:8.11.1 -s http://host.docker.internal:1234/v1/models`
      and, from a pod in a k3d cluster on `k3d-lan`, `curl -s http://host.k3d.internal:1234/v1/models`
      both printed the model list. The pod's first try, seconds after `k3d cluster create`,
      failed with `Could not resolve host`; `http://172.30.0.1:1234` worked at once and the name
      resolved once CoreDNS had reloaded (OPERATIONS, "LM Studio from WSL").

## Milestone 1 follow-ups

- [ ] Tilt acceptance on WSL and Linux (ADR-029): run `tilt up` against a k3d cluster on
      `k3d-lan`. Confirm the UI listens on loopback only (`ss -ltnp | grep 10350`),
      that on `--target wsl` a Windows browser opens `http://localhost:10350`, that Tilt
      reads the shared registry from the `local-registry-hosting` ConfigMap
      (`tilt get cluster default`), and that `tilt down` removes what it applied.
- [ ] Telemetry audit of GitHub Copilot CLI (ADR-016 item 11): find a documented,
      verified opt-out, then set it in the shell and record it in ADR-006, or record that
      none exists.

- [ ] Align host and CI shellcheck. shfmt is aligned (v3.14.1 in CI and on the host,
      2026-11-30; `script/update-report` flags the next release). shellcheck is still apt
      0.9.0 in CI against 0.11.0 on the host (SC2015 passed locally and failed in CI).
      Options: pin shellcheck in CI from its release with a sha256, as chezmoi is pinned,
      and/or pin the host's linters via mise.

Security and correctness:

- [ ] Refresh `homebrew/brew.lock` when Homebrew releases (ADR-011). It only anchors
      the verified first clone; `brew update` follows, so nothing installed is stale.
- [ ] Verify codex's SHA-256: the aqua registry entry declares no checksum, so the
      archive is trusted on GitHub TLS alone (ADR-009). A mise lockfile with
      checksums is one way.
- [ ] Spec 7.3 preflight "ext4 home" is not implemented.
- [ ] `repos_under_mnt` (depth 4) misses common Windows layouts and walks
      `C:\Windows` over 9P; scope it to user directories.
- [x] CI pinned chezmoi 2.72.0 while machines run Homebrew's current chezmoi. Aligned at
      2.74.2 on 2026-11-30. It will drift again as Homebrew moves; `script/update-report`
      now flags a newer chezmoi release under `== CI toolchain ==` (bump
      `CHEZMOI_VERSION` and `CHEZMOI_SHA256` together).
- [ ] M13 remainder: a clone interrupted between `git clone` and the exact-commit
      check is accepted later if its HEAD descends from the pin.
- [ ] `gpg.program` in the gitconfig still comes from `lookPath "gpg"`, so its
      rendering depends on the caller's PATH (the class of F5).
- [ ] `script/identity` does not exercise gpg signing (R19); only the format is
      asserted.
- [ ] M36: a foreign chezmoi config without the four data keys dies before
      `backup_foreign_config`, and the message says to remove it without a backup.
- [ ] M27: `script/identity` signs with `-c` overrides instead of the real gitconfig.
- [ ] M30: the GitHub probe in `script/identity` has no ServerAlive bound.
- [ ] M31: the gitconfig credential-helper comment overstates its guarantee.
- [ ] M3: `atomic_write` drops the target's mode and leaves its RETURN trap set.
- [ ] M4: `backup_file` has one-second granularity; two backups in a second collide.
- [ ] M9: an os-release file that exits non-zero aborts `require_supported_ubuntu`
      under `set -e` without the die message.
- [ ] M11: `detect_target` does not save and restore `nocasematch`.
- [ ] M28: `core.editor` falls back to nano while the shells prefer nvim > vim > code.
- [ ] M40: verify's message when chezmoi is missing from PATH is unclear.

Tests and CI:

- [ ] M1: the file selector's exit status is swallowed by process substitution in
      `tests/shell-syntax.sh` and `tests/format.sh`.
- [ ] M5: no tests for the `common.sh` helpers (confirm, backup_file, atomic_write).
- [ ] M10: no test for a missing os-release file or the `repos_under_mnt` depth
      boundary.
- [ ] M14: the analytics-order test reads text and misses `activate_homebrew`.
- [ ] M15: the partial-clone test commit inherits `commit.gpgsign`.
- [ ] M16: no test that install-homebrew accepts a descendant of the locked commit.
- [ ] M17: `script/packages`' install path is only source-grepped; run it on a stub.
- [ ] M18: the mise "latest"/"lts" refutes are comment-sensitive and miss
      single-quoted and `lts/*` forms.
- [ ] M19: the wsl branch of target detection is not exercised (fake osrelease).
- [ ] M20: no regression asserts for autoCommit/autoPush=false, the gpg|none choices
      and ephemeral.
- [ ] M23: the atuin-after-fzf order check does not skip comments.
- [ ] M24: the fish Homebrew prefix literal is not tied to the brew-shellenv template.
- [ ] M25: regex nits (rancher case, other telemetry assignment forms, chsh refute
      only at line start).
- [ ] M26: the FAKEBIN temp dir in `tests/placement-policy.sh` leaks on failure.
- [ ] M29: the `y\|yes` refute regex is literal under ERE.
- [ ] M33: no behavioural test of bootstrap's backup path (stub `chezmoi status`).
- [ ] M38: `conflict_case`'s temp file in `tests/bootstrap.sh` leaks on failure.
- [ ] M41: CI's re-clone detection by `.git` inode is weak; use a sentinel file.
- [ ] M42: CI's `chezmoi diff` scope hides non-deterministic run_onchange_ re-runs.
- [ ] M43 remainder: the formula-availability step hardcodes the profile list.
- [ ] M44: the CI backup check should grep `name = seed` in the backup.
- [ ] M46: more curl-pipe spellings to refute (`| /bin/bash`, `sudo -u root bash`,
      `$(curl|sh)`, `source <(curl)`).
- [ ] M47: the M7 strictness comment in `tests/placement-policy.sh`.
- [ ] ADR-023 acceptance, by hand: `./bootstrap apply --target wsl` installs both policy
      files; `claude mcp login atlassian` and `codex mcp login atlassian` both sign in; a
      Codex session lists the Atlassian tools, which shows Codex accepts the plain-string
      `identity.url`. Progress, 2026-12-02: the apply installed both files and Codex did not
      disable `atlassian`; the two sign-ins and the tool listing are still to do.
- [ ] `script/gpu-setup` passes nvidia-ctk's output through, so every apply prints "Wrote
      updated config to /etc/docker/daemon.json" and "It is recommended that docker daemon be
      restarted" even when the file is unchanged and no restart follows (seen 2026-12-02).
      Show that output only when daemon.json changed or nvidia-ctk failed.
- [ ] ADR-025 acceptance, by hand, in `dev`: (1) a new Claude Code session lists every allowed
      server and connector while Canva stays blocked; (2) a server in `mcp-local.json` loads,
      and stops loading once the file is removed and the policy re-applied; (3) `script/mcp
      policy suspend` fails verify and loads the connectors, `resume` passes again; (4)
      `claude mcp add --transport http probe https://example.com/mcp` is still refused. Also:
      whether Claude Code in WSL reads the Windows `managed-settings.d` (a server only in
      `mcp-local.json` here, and not in setup-dev-win's, shows it); `script/mcp install` registers
      in both Claude Code and Codex and Codex does not disable the entries.
