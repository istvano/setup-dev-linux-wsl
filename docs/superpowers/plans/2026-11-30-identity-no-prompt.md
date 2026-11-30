# identity check never prompts — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `script/identity` reports `not checked:` instead of prompting when the SSH signing key is locked and no agent holds it.

**Architecture:** One helper in `script/identity` decides key usability; `check_ssh_signing` and `check_github` consult it.

**Tech Stack:** Bash 5, ssh-keygen/ssh-add, `tests/identity.sh` (temporary HOME, stub ssh).

**Spec:** `docs/superpowers/specs/2026-11-30-identity-no-prompt-design.md`

## Global Constraints

- `set -Eeuo pipefail`; shfmt -i 2 -ci; `((!x))` never `((! x))`; tests/format.sh's only accepted local failure is docker-setup's `((!conflicts_only))` line.
- Exact strings: `not checked: commit signing (the key has a passphrase and no ssh-agent holds it; run ssh-add, then verify again)` and `not checked: GitHub authentication (the key has a passphrase and no ssh-agent holds it)`, at column 0.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `identity-check-no-prompt` only.

## Review Focus

1. A passphrase key **held by an agent** still gets the full signing check (no false "not checked"). Test.
2. `ssh-add` absent, or no agent running (`ssh-add -l` exit 2) → "not held". Test.
3. Nothing in any path can read a passphrase from the terminal: tests run with stdin from /dev/null and a timeout, so a prompt fails the test rather than hanging it.
4. An unlocked key whose signing genuinely fails still fails.
5. The `key::` literal case: held → runs; not held → not checked.

---

### Task 1: lock detection, both checks, records

**Files:** Modify `script/identity`, `tests/identity.sh`, `docs/OPERATIONS.md`, `TASKS.md`.

**Interfaces:** Produces in `script/identity`: `signing_key_usable KEY` → return 0 when unlocked or held, 1 when locked and not held (no output). `KEY` is the expanded `user.signingkey`.

- [ ] **Step 1: Tests first** in `tests/identity.sh` (generate one extra key with `-N secret`; start a private `ssh-agent -s` for the held case and kill it in the trap): passphrase key, no agent → identity exits 0, prints the commit-signing `not checked:` line, no `[FAIL]`, and does not attempt a commit; same with `SSH_AUTH_SOCK` unset and with an `ssh-add` stub exiting 2; passphrase key added to the private agent → `A signed commit was created and verified.`; GitHub section prints its `not checked:` line in the locked case and the existing warning otherwise; existing unlocked cases unchanged; every identity invocation in the file runs `</dev/null` under `timeout 20` (Review Focus 3).
- [ ] **Step 2:** `bash tests/identity.sh` — FAIL. **Step 3:** implement per the design. **Step 4:** full suite — PASS.
- [ ] **Step 5:** OPERATIONS and TASKS per the design's Records. Commit `fix: identity check never asks for the key's passphrase` (+ `docs:` commit if separate) and push.
