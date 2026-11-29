# L5 Agent Policy (setup-dev-linux-wsl) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Render the Mac's approved MCP catalogue into `/etc/claude-code/managed-settings.json` (with `ai-agents`) and `/etc/codex/requirements.toml` (with `dev`) on both targets, apply it from bootstrap, and check it in verify.

**Architecture:** One catalogue file `mcp/catalogue.json`; one script `script/agent-policy` that renders both policy files from it, compares (`--check`) or installs them with `sudo install` after a backup; a bootstrap step and a verify check; on `--target wsl` an INFO line about the Windows policy.

**Tech Stack:** Bash 5, jq (core profile), python3 for rendering if simpler than jq for TOML (the repo already uses python3 in docker-setup), shell tests with fakes (`tests/lib.sh`).

**Spec:** `docs/superpowers/specs/2026-11-29-agent-policy-design.md`

## Global Constraints

- Bash scripts: `#!/usr/bin/env bash`, `set -Eeuo pipefail`, source `script/lib/common.sh`; `require_not_root`; sudo per command.
- Gate: every `tests/*.sh` passes (`REQUIRE_LINTERS=1 REQUIRE_CHEZMOI=1 ./script/test`); new test files join `TESTS` in `script/test`. Format with `shfmt -i 2 -ci`; avoid `((! x))` (write `((!x))`); local shfmt 3.14.1 differs from CI's 3.13.1 only on the existing `((!conflicts_only))` line in `script/docker-setup` (tests/format.sh fails locally on it; accepted).
- Catalogue, exactly (name → command), in this order:
  - `context7` → `["npx", "-y", "@upstash/context7-mcp@4.0.2"]`
  - `fetch` → `["uvx", "mcp-server-fetch@2026.8.18"]`
  - `git` → `["uvx", "mcp-server-git@2026.8.18"]`
  - `sequential-thinking` → `["npx", "-y", "@modelcontextprotocol/server-sequential-thinking@2026.7.4"]`
  - `atlassian` → `["npx", "-y", "mcp-remote@0.1.38", "https://mcp.atlassian.com/v1/sse"]`
  - `slack` → `["npx", "-y", "slack-mcp-server@1.3.0"]`
- Claude file content, exactly these three keys in this order: `allowManagedMcpServersOnly: true`, `allowedMcpServers: [{"serverCommand": [...]}, ...]` (catalogue order), `deniedMcpServers: []`; two-space JSON, trailing newline. No `wslInheritsWindowsSettings` (Windows-only).
- Codex file: one `[mcp_servers.<name>]` table per server whose `identity` requires the exact executable and the ordered arguments. A string `command` that ignores arguments is never written. If Codex's documented matcher cannot express that, write no Codex file, log why, record the gap in TASKS.
- Pinning rules (from setup-dev-mac `tests/mcp-policy.sh`): for an argument following a resolver (`npx`, `uvx`, `pipx`, `bunx`, `pnpm`, `dlx`) that is a package spec, it must carry a version (`@` after any leading `@scope/`) and must not end in `@latest|@next|@beta|@canary|@*`. Names match `^[a-z0-9-]+$` and are unique.
- Files installed `0644 root:root`; directory created if absent; an existing file whose content differs is copied to `<file>.backup.<UTC yyyymmddThhmmssZ>` first; nothing is ever deleted.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `agent-policy` (draft PR #16) only.

## Review Focus

1. **A malformed rendered file**: Claude Code refuses to start on an unparsable managed settings file. The rendered JSON must parse (`jq -e .`) and the TOML must parse (python3 `tomllib`) before install; a render that does not parse aborts with nothing installed. Test in Task 1.
2. **verify run as a normal user with no sudo**: `--check` reads the installed files (world-readable) and never calls sudo. Test in Task 1.
3. **A profile list with neither agent** (`core` only): nothing written, nothing checked, "nothing to do" logged. Test in Task 1.
4. **An operator-edited policy file**: apply backs it up before replacing; `--check` reports it as drift with a diff summary. Test in Task 1.
5. **WSL without the Windows policy**: verify's INFO line says Claude Code is using the root-writable `/etc/claude-code`, and verify still passes. Test in Task 2.

---

### Task 1: Catalogue and `script/agent-policy`

**Files:**
- Create: `mcp/catalogue.json`, `script/agent-policy` (executable), `tests/agent-policy.sh`, `tests/fixtures/agent-policy/managed-settings.json` and `.../requirements.toml` (golden renders)
- Modify: `script/test` (`TESTS` gains `agent-policy` after `docker-substrate`)

**Interfaces:**
- Produces: `script/agent-policy --profiles CSV [--check]` — exit 0 ok/applied, 1 drift or failure. Env overrides for tests only: `AGENT_POLICY_CLAUDE_DIR` (default `/etc/claude-code`), `AGENT_POLICY_CODEX_DIR` (default `/etc/codex`).
- `mcp/catalogue.json`: `[{"name": "context7", "command": ["npx", ...]}, ...]`.

- [ ] **Step 1: Look up Codex's matcher.** Read OpenAI's Codex config reference, `requirements.toml` section (https://developers.openai.com/codex/config-reference and https://developers.openai.com/codex/enterprise/managed-configuration). Decide the exact TOML for "exact executable, ordered arguments"; write it into the golden fixture `requirements.toml` and quote the documentation's wording in a comment at the top of the renderer. If it cannot be expressed, follow the Global Constraint's no-file fallback instead.
- [ ] **Step 2: Write `tests/agent-policy.sh`** (fakes: `sudo` that logs and execs, temp dirs via the two env overrides). Cases: catalogue validation (all six present in order; each command pinned per the rules; an injected `@latest`, an unversioned `npx -y foo`, a duplicate name and a bad name each fail validation — test the validator through a temp catalogue via an env override `AGENT_POLICY_CATALOGUE`); render equals both golden fixtures byte for byte; rendered JSON parses with `jq -e .` and TOML parses with `python3 -c 'import tomllib,sys; tomllib.load(open(sys.argv[1],"rb"))'`; `--profiles core,ai-agents` writes only the Claude file, `core,dev` only the Codex file, `core` nothing (`nothing to do`); `--check` on clean / missing / edited installs → 0 / 1 (`drift: ... missing`) / 1 (`drift: ... differs`), and `--check` never calls sudo; apply over an edited file makes `*.backup.*` with the old content then installs via `sudo install -m 0644`; a second apply changes nothing; run as root (`EUID` override or the repo's existing root-refusal test pattern) is refused; `refute_match` on the script for `rm `/`--force` deletions.
- [ ] **Step 3:** `bash tests/agent-policy.sh` — FAIL (script missing).
- [ ] **Step 4: Implement** `mcp/catalogue.json` and `script/agent-policy` per the Global Constraints (render to temp files, validate the catalogue, parse-check both renders, then compare or install).
- [ ] **Step 5:** `bash tests/agent-policy.sh` and the rest of the suite — PASS.
- [ ] **Step 6: Commit** `feat: script/agent-policy renders the Mac's MCP catalogue for Claude Code and Codex` and push.

### Task 2: bootstrap step and verify

**Files:**
- Modify: `bootstrap` (step after "Homebrew packages"; header "Order:" comment), `script/verify`, `script/lib/common.sh` (if the INFO helper lives there)
- Test: `tests/bootstrap.sh`, `tests/agent-policy.sh`

**Interfaces:** Consumes `script/agent-policy --profiles CSV [--check]`. Produces `windows_claude_policy_info` (prints one INFO line; never fails), file path overridable by `WINDOWS_CLAUDE_POLICY` (default `/mnt/c/Program Files/ClaudeCode/managed-settings.json`).

Behaviour:
- bootstrap: `run_step "agent policy" "$ROOT/script/agent-policy" --profiles "$profiles"` after "Homebrew packages" (plan runs `--check` through `run_step`).
- verify: `check "agent policy" "$ROOT/script/agent-policy" --profiles "$profiles" --check` when `ai-agents` or `dev` is selected; on `target == wsl`, call `windows_claude_policy_info`: present with `"wslInheritsWindowsSettings": true` → `log "Windows Claude Code policy: in place; Claude Code in this distro follows it."`; otherwise → `log "Windows Claude Code policy: not found; Claude Code in this distro uses /etc/claude-code, which root here can change. Run setup-dev-win's dotfiles stage."`.

- [ ] **Step 1: Tests first**: bootstrap has the step line after "Homebrew packages" and before `apply_chezmoi`; verify contains the `agent policy` check under the profile condition; `windows_claude_policy_info` prints each message for a fixture file with the key true, with it false/absent, and for a missing file, and returns 0 in all three.
- [ ] **Step 2:** tests — FAIL. **Step 3:** implement. **Step 4:** full suite — PASS.
- [ ] **Step 5: Commit** `feat: bootstrap applies the agent policy; verify checks it and reports the Windows policy` and push.

### Task 3: Records

**Files:** `docs/DECISIONS.md` (ADR-019 "Agent policy: the Mac's MCP catalogue for Claude Code and Codex"), `docs/OPERATIONS.md` (section: what is installed where, adding a catalogue server with `claude mcp add <name> -- <exact command>`, how to bump a pin in all three repositories, acceptance checks from the design), `README.md` (one line under what bootstrap does), `TASKS.md` (close L5; add under Milestone 5 "update report covers the MCP catalogue pins"; the Codex gap if Task 1 used the fallback).

- [ ] **Step 1:** Write the records from the design and the code as built (quote the Codex matcher form actually used, and the Claude Code version that introduced `wslInheritsWindowsSettings` if found in Anthropic's docs or changelog; otherwise say it is unrecorded).
- [ ] **Step 2:** Full suite — PASS. **Step 3: Commit** `docs: ADR-019, agent policy` and push.
