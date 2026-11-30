# L6 update-report — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./script/update-report` lists what an update would change and every stale pin, read-only.

**Architecture:** One Bash script plus a small library of pure parsers (catalogue specs, workflow pins, version comparison) so they are unit-tested without network; fakes on PATH for curl/brew/apt/mise.

**Tech Stack:** Bash 5, curl, python3 (JSON), jq, `tests/lib.sh`.

**Spec:** `docs/superpowers/specs/2026-11-30-update-report-design.md`

## Global Constraints

- `#!/usr/bin/env bash`, `set -Eeuo pipefail`, source `script/lib/common.sh`; `require_not_root`; no `sudo` anywhere in the script (a test refutes it); never installs/upgrades/removes (tests refute `apt-get install|upgrade|remove`, `brew install|upgrade|uninstall`, `mise install|use`, `rm -rf`).
- Exit 0 unless the script itself fails; unreachable source → `not checked: <what> (<why>)`; stale pin → `warn` with the bump instruction; up to date → `success`.
- Section headers exactly: `== Declared but not installed ==`, `== Waiting to upgrade ==`, `== Pinned tools ==`, `== MCP catalogue ==`, `== CI toolchain ==`.
- Mac copy URL: `https://raw.githubusercontent.com/istvano/setup-dev-mac/main/mcp/managed-settings.json`. GitHub API base `https://api.github.com`; send `Authorization: Bearer $GITHUB_TOKEN` only when set. Every curl has `--max-time 20`.
- shfmt -i 2 -ci; `((!x))`; avoid `A && B || C` one-liners (CI shellcheck 0.9.0 flags SC2015); tests/format.sh's accepted local failures: docker-setup `((!conflicts_only))`, test-install `((!result_printed))`. New test file joins `TESTS` in `script/test`.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `update-report` only. Quote heredoc delimiters.

## Review Focus

1. **Offline machine:** every network section prints `not checked:` and the script exits 0 quickly (bounded by `--max-time`). Test in Task 2.
2. **GitHub rate limit (HTTP 403 with rate-limit headers):** `not checked: … (GitHub API rate limit; set GITHUB_TOKEN)`, not "up to date". Test in Task 2.
3. **A catalogue entry whose package has a scope (`@upstash/context7-mcp@4.0.2`) or a trailing URL argument (mcp-remote … https://…):** the package name and version are parsed correctly and the URL ignored. Test in Task 1.
4. **Mac copy differs only in order or has an extra server:** reported as divergence naming the servers, both directions. Test in Task 1.
5. **No recorded profiles (bootstrap never ran):** dies with the same "run bootstrap first" guidance verify gives, before any network call. Test in Task 2.

---

### Task 1: parsers (library)

**Files:** Create `script/lib/update-report.sh`, `tests/update-report.sh`; modify `script/test`.

**Interfaces (produced):**
- `catalogue_pins FILE` → lines `registry<TAB>package<TAB>version` (npm for `npx`, pypi for `uvx`) from `mcp/catalogue.json`.
- `mac_divergence LOCAL_CATALOGUE MAC_SETTINGS_JSON` → lines `only here: <cmd json>` / `only on the Mac: <cmd json>` (ordered serverCommand arrays compared as exact JSON), empty when identical as sets.
- `workflow_pins DIR` → lines `kind<TAB>name<TAB>version` for `go install <module>@vX` (kind `go`, name = GitHub `owner/repo` derived from the module path: `mvdan.cc/sh/v3/cmd/shfmt` → `mvdan/sh`, `github.com/rhysd/actionlint/...` → `rhysd/actionlint`, `github.com/zricethezav/gitleaks/v8` → `gitleaks/gitleaks` per its upstream rename — keep an explicit small table for non-GitHub module paths), `CHEZMOI_VERSION=x` (kind `release`, `twpayne/chezmoi`), and `uses: owner/repo@<sha> # vX` (kind `action`, name `owner/repo`, version `vX`).
- `version_newer A B` → 0 when B is a newer version than A (numeric dot-compare, leading `v` ignored).

- [ ] **Step 1: Tests first** with fixture files under `tests/fixtures/update-report/` (a catalogue copy, a Mac settings JSON identical/reordered/extra, a workflow excerpt): exact parser outputs for every case including Review Focus 3 and 4; `version_newer 3.13.1 3.14.0` → 0, `3.13.1 3.13.1` → 1, `v1.7.12 1.7.9` → 1.
- [ ] **Step 2:** `bash tests/update-report.sh` — FAIL. **Step 3:** implement. **Step 4:** full suite — PASS. **Step 5: Commit** `feat: update-report parsers (catalogue, Mac divergence, workflow pins)` and push.

### Task 2: `script/update-report` sections

**Files:** Create `script/update-report`; modify `tests/update-report.sh`.

**Interfaces:** Consumes Task 1's functions; reads profiles/target/shell the way `script/verify` does; uses `script/render-brewfile`, `script/apt-base --check`, `script/apt-vendor --check`.

- [ ] **Step 1: Tests first** (fakes on PATH: `curl` serving fixture JSON by URL or failing, `brew`, `apt`, `mise`; a temp HOME with a recorded chezmoi config): all five headers in order; declared-but-not-installed reports a fake missing formula; waiting-to-upgrade shows only repo-declared apt packages and declared formulae, plus `mise outdated` rows and the apt freshness note; Homebrew lock older than the fake latest → warn naming `homebrew/brew.lock` tag and commit and `script/install-homebrew`; an MCP pin older than npm latest → warn; Mac divergence → listed; CI toolchain older than latest → warn; Review Focus 1 (curl always fails → `not checked:` per network check, exit 0), 2 (fake 403 with `x-ratelimit-remaining: 0` → the rate-limit not-checked line), 5 (no recorded profiles → dies before any curl, verify's guidance); `GITHUB_TOKEN` set → the Authorization header is passed (fake curl logs argv), unset → absent; static refutations from the Global Constraints.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** full suite — PASS. **Step 5: Commit** `feat: script/update-report, read-only` and push.

### Task 3: Records

**Files:** `docs/DECISIONS.md` (ADR-022 from the design), `docs/OPERATIONS.md` (running it, reading each section, how to act on a stale pin per kind, `GITHUB_TOKEN`), `README.md` (one line), `TASKS.md` (close both L6 update-report items; L6 stays open only for test-install's on-machine acceptance).

- [ ] Write from the design and the code as built (quote exact strings); full suite — PASS; commit `docs: ADR-022, update-report` and push.
