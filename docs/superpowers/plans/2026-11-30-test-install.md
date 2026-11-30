# L6 test-install (setup-dev-linux-wsl) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `script/test-install` proves a first install of `--target linux` in a throwaway machine: bootstrap, a second apply, verify, and a k3d/published-port smoke step, ending with one PASS/FAIL line.

**Architecture:** One Bash script with guarded steps; a small library for the subnet-clash decision; shell tests with a fake marker, fake bootstrap/verify, and fake docker/k3d/curl.

**Tech Stack:** Bash 5, iproute2 (`ip -4 route`), k3d, docker, curl, `tests/lib.sh`.

**Spec:** `docs/superpowers/specs/2026-11-30-test-vm-design.md` (section "`script/test-install`").

## Global Constraints

- `#!/usr/bin/env bash`, `set -Eeuo pipefail`, source `script/lib/common.sh`; `require_not_root`. shfmt -i 2 -ci; `((!x))` never `((! x))`; tests/format.sh's only accepted local failure is docker-setup's `((!conflicts_only))` line. New test files join `TESTS` in `script/test`.
- Marker: refuse unless `/etc/setup-dev-test-machine` exists or `SETUP_DEV_TEST_MACHINE=1` (marker path overridable for tests only via `TEST_INSTALL_MARKER`).
- Bootstrap arguments, exactly: `./bootstrap apply --target linux --non-interactive --git-name "setup-dev test" --git-email "test-install@example.invalid"` plus `--profiles CSV` when given.
- Result line, exactly: `setup-dev-test-install: PASS` or `setup-dev-test-install: FAIL (<step>)` with `<step>` one of `bootstrap`, `second apply`, `verify`, `smoke`; exit 0 only on PASS. It is the last line printed.
- Subnet note, exactly: `note: substrate subnet overridden to <cidr> (Default Switch uses <its subnet> this boot)`.
- Smoke step: cluster name `test-install-smoke`; web container name `test-install-web`, published `-p 127.0.0.1:8080:80`; both removed on success and on failure.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `test-install` (draft PR #20) only.

## Review Focus

1. **Run on a real machine by mistake:** no marker → refuses before any command runs, exit 1. Test in Task 1.
2. **A step fails:** later steps do not run; the result names the failing step; the smoke step's cleanup still runs if the smoke step started. Tests in Tasks 1–2.
3. **Default Switch inside 172.30.0.0/16:** the override CIDR does not overlap any guest route and is passed to every step (bootstrap persists it in `substrate.env`). Test in Task 1.
4. **Cloud-init still running when test-install starts:** it waits (`cloud-init status --wait` when cloud-init exists, then the dpkg/apt locks, bounded) instead of racing apt. Test in Task 1 (fake `cloud-init`).
5. **verify must see a fresh session:** verify and smoke run in a new login shell (`sudo -u "$USER" -i` or `bash -lc` with the docker group active), so a pending docker group is not mistaken for a broken install. Test in Task 1 (command form asserted).

---

### Task 1: `script/test-install` — guards, subnet decision, bootstrap, second apply, verify

**Files:** Create `script/test-install`, `script/lib/test-install.sh`, `tests/test-install.sh`; modify `script/test` (`TESTS` gains `test-install` after `gpu-check`).

**Interfaces:**
- Produces in `script/lib/test-install.sh`: `substrate_subnet_choice ROUTES DEFAULT` → prints the CIDR to use (DEFAULT when no route overlaps it, else the first /16 of `172.31.0.0/16, 172.29.0.0/16, 172.28.0.0/16, … 172.16.0.0/16` that overlaps no route); `ROUTES` is `ip -4 route` text. `cidr_overlaps A B` → 0 when the two IPv4 CIDRs overlap.
- Produces: `script/test-install [--profiles CSV]`; env `TEST_INSTALL_MARKER`, `SETUP_DEV_TEST_MACHINE` (above); `TEST_INSTALL_ROUTES_CMD` test-only override for the route listing.

- [ ] **Step 1: Tests first** (`tests/test-install.sh`, temp copy of the repo layout with fake `bootstrap` and `script/verify` that log their argv and exit with a status chosen by env): no marker → exit 1, nothing logged; marker + root (EUID override pattern used elsewhere in tests) → refused; happy path → bootstrap logged twice with the exact arguments, verify logged once via a login shell, last line `setup-dev-test-install: PASS` (the smoke step stubbed out via a test hook until Task 2 — name the hook `TEST_INSTALL_SKIP_SMOKE=1`, test-only, and assert the script prints `not checked: smoke (TEST_INSTALL_SKIP_SMOKE)` when it is set); bootstrap fails → `FAIL (bootstrap)`, second apply and verify not run; second apply fails → `FAIL (second apply)`; verify fails → `FAIL (verify)`; `--profiles core,dev` passed through; fake `cloud-init` records `status --wait` was called before bootstrap; `substrate_subnet_choice`: no clash → default; route `172.30.16.0/20 dev eth0` → `172.31.0.0/16` and the note line; routes covering 172.31 and 172.30 → `172.29.0.0/16`; the chosen subnet appears as `SUBSTRATE_NETWORK_SUBNET` in every bootstrap invocation's environment (fake bootstrap logs it); `refute_match` for `rm -rf` / `--force` in the script.
- [ ] **Step 2:** `bash tests/test-install.sh` — FAIL. **Step 3:** implement. **Step 4:** full suite — PASS.
- [ ] **Step 5: Commit** `feat: script/test-install proves a first install in a throwaway machine` and push.

### Task 2: the smoke step

**Files:** Modify `script/test-install`, `tests/test-install.sh`.

**Interfaces:** Consumes Task 1's step runner. Reads the substrate network and registry names the same way `script/docker-substrate` does (`SUBSTRATE_NETWORK`, default `k3d-lan`; registry from `substrate.env` when present) — read that script first and reuse its defaults, do not hard-code a second copy if a shared helper exists.

Behaviour, in a new login shell after verify:
1. `k3d cluster create test-install-smoke --network <substrate network> --wait --timeout 300s` (add `--registry-use` for the shared registry when the kubernetes profile created one); then poll `kubectl --context k3d-test-install-smoke get nodes` until every node is `Ready`, at most 300 s; then `k3d cluster delete test-install-smoke`.
2. `docker run -d --name test-install-web -p 127.0.0.1:8080:80 nginx:stable`; poll `curl -fsS http://127.0.0.1:8080/` until it succeeds, at most 60 s; `docker rm -f test-install-web`.
3. A trap removes both (cluster delete, container rm) when the step fails or is interrupted; cleanup errors are logged, not fatal.
4. With the kubernetes profile not selected, the k3d half prints `not checked: k3d cluster (kubernetes profile not selected)`; with runtime-docker not selected, the whole step prints `not checked: smoke (runtime-docker not selected)`.

- [ ] **Step 1: Tests first** (fakes for `k3d`, `kubectl`, `docker`, `curl` that log and succeed/fail by env): happy path → cluster created on the substrate network, nodes polled, cluster deleted, container run with exactly `-p 127.0.0.1:8080:80`, curl succeeded, container removed, PASS; node never Ready (fake) → `FAIL (smoke)` and both cleanups logged; curl never succeeds → `FAIL (smoke)`, container removed; kubernetes absent → the k3d `not checked:` line, PASS; runtime-docker absent → the smoke `not checked:` line, PASS; `TEST_INSTALL_SKIP_SMOKE` removed from the happy-path test (keep its own test).
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** full suite — PASS.
- [ ] **Step 5: Commit** `feat: test-install smoke step, k3d cluster and a loopback-published container` and push.

### Task 3: Records

**Files:** `docs/DECISIONS.md` (ADR-021 "test-install runs in a throwaway machine": the design's decisions, the marker rule, the subnet-clash rule, the smoke step and its Docker Hub dependency, that the Hyper-V harness lives in setup-dev-win), `docs/OPERATIONS.md` (what test-install does, how to run it in another throwaway with `SETUP_DEV_TEST_MACHINE=1`, reading the result line), `README.md` (one line), `TASKS.md` (L6 split: test-install done via this PR, acceptance through setup-dev-win's test-vm; update-report stays open).

- [ ] **Step 1:** write the records from the design and the code as built (quote the exact strings). **Step 2:** full suite — PASS. **Step 3: Commit** `docs: ADR-021, test-install` and push.
