# The `mcp` command, catalogue additions, local servers, suspend (setup-dev-linux-wsl) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The catalogue gains `source` and 13 entries; `script/agent-policy` installs a
machine-local file as a Claude Code drop-in and a Codex section, and can suspend and resume
the Claude Code file; `script/mcp` is the operator's command (`list`, `versions`, `repin`,
`install`, `policy …`).

**Architecture:** `script/agent-policy` stays the engine that bootstrap and verify call; its
embedded Python validates `source` and the local file and renders the drop-in and the Codex
local section. `script/mcp` (bash plus `jq`/python3) is the front: `policy` subcommands call
`agent-policy` with the profiles recorded in chezmoi; the rest read the catalogue and call
`claude`, `codex` and `curl`.

**Tech Stack:** Bash 5, python3 3.11+ (json, tomllib), jq, `tests/lib.sh`, `./script/test`.

**Spec:** `docs/superpowers/specs/2026-12-02-mcp-catalogue-local-suspend-design.md` in
setup-dev-mac (branch `mcp-catalogue-local`, later `main`).

## Global Constraints

- **The catalogue**, `mcp/catalogue.json`, exactly the 19 entries below, this order, one entry
  per line, keys in the order name, source, command|url:
  ```json
  [
    { "name": "context7", "source": "user", "command": ["npx", "-y", "@upstash/context7-mcp@4.9.1"] },
    { "name": "fetch", "source": "user", "command": ["uvx", "mcp-server-fetch@2026.11.27"] },
    { "name": "git", "source": "user", "command": ["uvx", "mcp-server-git@2026.11.27"] },
    { "name": "sequential-thinking", "source": "user", "command": ["npx", "-y", "@modelcontextprotocol/server-sequential-thinking@2.2.0"] },
    { "name": "atlassian", "source": "user", "url": "https://mcp.atlassian.com/v2/mcp" },
    { "name": "slack", "source": "user", "command": ["npx", "-y", "slack-mcp-server@1.3.0"] },
    { "name": "context7-remote", "source": "project", "url": "https://mcp.context7.com/mcp" },
    { "name": "context7-plugin", "source": "plugin", "url": "https://mcp.context7.com/mcp?client=claude-code-plugin" },
    { "name": "chrome-devtools", "source": "plugin", "command": ["npx", "chrome-devtools-mcp@1.11.0"] },
    { "name": "playwright", "source": "user", "command": ["npx", "-y", "@playwright/mcp@0.0.86"] },
    { "name": "github", "source": "plugin", "url": "https://api.githubcopilot.com/mcp/" },
    { "name": "gmail", "source": "connector", "url": "https://gmailmcp.googleapis.com/mcp/v1" },
    { "name": "google-calendar", "source": "connector", "url": "https://calendarmcp.googleapis.com/mcp/v1" },
    { "name": "google-drive", "source": "connector", "url": "https://drivemcp.googleapis.com/mcp/v1" },
    { "name": "google-docs", "source": "connector", "url": "https://docsmcp.googleapis.com/mcp/v1" },
    { "name": "google-sheets", "source": "connector", "url": "https://sheetsmcp.googleapis.com/mcp/v1" },
    { "name": "google-slides", "source": "connector", "url": "https://slidesmcp.googleapis.com/mcp/v1" },
    { "name": "excalidraw", "source": "connector", "url": "https://mcp.excalidraw.com/mcp" },
    { "name": "claude-docs", "source": "connector", "url": "https://api.anthropic.com/v1/pages/mcp" }
  ]
  ```
  It is byte for byte setup-dev-mac's `mcp/catalogue.json`. `source` is `user` (the operator
  registers it), `plugin`, `connector` (claude.ai) or `project` (a project's `.mcp.json`);
  only `user` entries are installed or repinned.
- **Renders:** the Claude Code file stays byte for byte setup-dev-mac's
  `mcp/managed-settings.json` (19 lines, catalogue order); the Codex file gains the 13 tables
  in catalogue order, unchanged style. `source` is not rendered.
- **Catalogue rules added:** keys exactly `{name, source, command}` or `{name, source, url}`;
  `source` in the four values; a `connector` has a `url`; names `^[a-z0-9][a-z0-9-]*$`, unique.
  Existing rules unchanged (https only, no `*`, pinned npx/uvx).
- **Local file:** `${AGENT_POLICY_LOCAL:-${XDG_CONFIG_HOME:-$HOME/.config}/setup-dev-linux-wsl/mcp-local.json}`,
  a JSON array in the catalogue's shape, `source` optional (default `user`). Catalogue rules,
  except: `http://` is allowed for `127.0.0.1`, `localhost` or `[::1]` with an explicit numeric
  port; names must not equal catalogue names. Absent: nothing local. Invalid: nothing is
  installed, exit non-zero, the entry named.
- **Local renders:**
  - Claude Code drop-in `<claude dir>/managed-settings.d/50-local.json`:
    `{`, `  "allowedMcpServers": [`, the entries in the Mac line format joined by `,\n`, `  ]`,
    `}`, trailing newline; installed like the managed file (0644, sudo install, backup of a
    differing file); removed (after a backup) when the local file is absent or empty.
  - Codex: the local tables appended to `requirements.toml` after a line
    `# machine-local: from <local file path>`, same table style.
- **Suspension:** Claude Code only. `script/agent-policy --suspend` moves
  `<claude dir>/managed-settings.json` and the drop-in (if any) to
  `<claude dir>/suspended/managed-settings.json.<UTC yyyymmddThhmmssZ>` and
  `50-local.json.<same stamp>`; `--resume` re-renders and installs (not the moved copy) and
  removes `suspended/`. A normal install also clears a suspension. `--check` while suspended
  prints `Claude Code MCP policy SUSPENDED since <yyyy-mm-ddThh:mm:ssZ>; run script/mcp policy resume`
  and exits 1. `--suspend` with nothing installed: `No Claude Code MCP policy is installed; nothing to suspend.`;
  `--resume` when not suspended: `The Claude Code MCP policy is not suspended.`
- **`script/mcp` surface**, same words and output formats as setup-dev-mac's `script/mcp`:
  - `list` — header `NAME	SOURCE	ORIGIN	ENTRY	REGISTERED`; REGISTERED for `user`
    entries is `yes|differs|no` against Claude Code's user `mcpServers` in
    `${CLAUDE_CONFIG_FILE:-$HOME/.claude.json}`, then `/` and the same against Codex's
    `[mcp_servers.<name>]` in `${CODEX_CONFIG_FILE:-$HOME/.codex/config.toml}` (e.g. `yes/no`);
    `-` otherwise;
  - `versions` — `current  <name> <version>`, `behind   <name> <pinned> -> <latest>`,
    `unknown  <name> <pinned> (registry unreachable)`, `no pin   <name> (url)`, plugin lines end
    ` (pin follows the plugin)`; npm `https://registry.npmjs.org/<package>` `dist-tags.latest`,
    PyPI `https://pypi.org/pypi/<package>/json` `info.version`;
  - `repin NAME...|--all [--dry-run]` — `user` npx/uvx catalogue entries; rewrites only the
    version, keeps the catalogue's formatting, re-renders the golden files' source (the
    catalogue) and runs `tests/agent-policy.sh`; footer
    `Make the same change in setup-dev-mac (mcp/catalogue.json) and setup-dev-win (mcp\catalogue.json):`
    then `  <name> <old> -> <new>` lines; never commits; refusals `<name> has no version to pin`,
    `<name>'s pin follows its plugin`, `<name> is machine-local; edit <local file>`;
  - `install NAME...|--all` — `user` entries, catalogue and local, into Claude Code
    (`claude mcp add -s user NAME -- <cmd…>` / `claude mcp add --transport http -s user NAME URL`,
    after `claude mcp remove -s user NAME` when it differs) and into Codex
    (`codex mcp add NAME -- <cmd…>` / `codex mcp add NAME --url URL`, after `codex mcp remove NAME`
    when it differs); refused with `<name> is not in the installed policy; run script/mcp policy apply first.`
    when the installed Claude Code file (or the drop-in, for a local entry) lacks it;
    `<name> is brought by <its plugin|claude.ai|a project's .mcp.json>; there is nothing to install.`;
  - `policy apply|verify|diff|suspend|resume` — `agent-policy` with the profiles from
    `chezmoi_data '.profiles | join ","'` (as `script/verify` reads them); `verify` is `--check`;
    `diff` prints `diff -u` of each render against its target.
- **update-report:** the Mac comparison fetches setup-dev-mac's `mcp/catalogue.json` and
  compares whole entries (name, source, command or url) as exact JSON, order-insensitive;
  `catalogue_pins` ignores `source` and keeps its rows.
- **Hardening ported from setup-dev-mac** (its final review, 2026-12-02; amends the rules above;
  Ruling: the ports copy the hardened behaviour, not the first version — cost if wrong: extra
  work in Tasks 1–2):
  - URLs are parsed with `urllib.parse.urlsplit`: the scheme must be literally `http` or
    `https`; `@` in the netloc is refused; `*` is refused anywhere; the port is empty or all
    digits; catalogue URLs are https only; a local loopback `http` URL needs an explicit port.
    Refused examples (one test each): `https://localhost:1@*/mcp`, `https://127.0.0.1:443*/mcp`,
    `http://127.0.0.1:5055@evil.example/mcp`, `http://127.0.0.1:5055/*`, `*://localhost/mcp`.
  - Resolver commands (npx, uvx, …): before the package spec only `-y`, `--yes`, `-q`,
    `--quiet` and `--package`/`-p`/`--from` with a pinned value (`--flag value` or
    `--flag=value`) are allowed; anything else is refused with
    `<program> flag <flag> is not allowed before the package spec; only -y, --yes, -q, --quiet and pinned --package/-p/--from are`.
    Arguments after the spec are the server's.
  - Local file: refused unless owned by the invoking user and not group- or world-writable;
    validated and rendered from ONE read. Before the sudo step, the entries the drop-in allows
    are printed with `diff -u` against the installed drop-in (on `--resume`, against the
    suspended copy) and the line `These entries widen the allowlist on this machine.`; the
    same for the Codex local section.
  - The drop-in is installed first as root-owned `50-local.json.new`, then re-read as root:
    its sha256 must equal the bytes shown and its content must be exactly
    `{"allowedMcpServers": [...]}` (one-key entries) before `mv` into place; any failure removes
    `.new` and exits non-zero, and a trap removes it on interruption.
  - `--check` fails, naming them, on any `managed-settings.d/*.json` other than `50-local.json`,
    and when the Claude Code directory or `managed-settings.d` is not root-owned or is group-
    or world-writable.
  - Lessons from the Mac build: never capture a function that sets globals or creates temp
    files inside `$(...)`; check statuses inside `$(...)` (no errexit there); a self-referencing
    grep excludes its own file; tests never touch the real `mcp/` files and use fixed pins in a
    temporary repo copy; prefer python3 over bash pattern substitution for text expectations.
- **Repository rules:** `set -Eeuo pipefail`, shfmt `-i 2 -ci`, `((!x))`; `./script/test`
  passes before every commit (only accepted local skip on macOS: `dpkg-query`); commits end
  with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; push to `mcp-command` only.

## Review Focus

1. **The renders stop matching the Mac** after `source` is added (it must not be rendered).
   Golden files are the Mac's bytes. Task 1.
2. **A bad local file reaches `/etc`** (wildcard, unpinned, colliding name, `http://` to a
   non-loopback host, loopback without a port). Task 2: refused, named, nothing written.
3. **Suspend half-applies** or `--check` reports a suspended policy as "missing" instead of
   SUSPENDED. Task 2.
4. **`install` writes a Codex entry the policy disables** (name or identity mismatch) or
   registers a server the installed policy refuses. Task 3.
5. **`repin` breaks a scoped package or the formatting.** Task 3.

---

### Task 1: `source`, the 13 entries, update-report

**Files:**
- Modify: `mcp/catalogue.json`, `script/agent-policy` (validator), `tests/agent-policy.sh`,
  `tests/fixtures/agent-policy/managed-settings.json`, `tests/fixtures/agent-policy/requirements.toml`,
  `script/update-report`, `script/lib/update-report.sh`, `tests/update-report.sh` and its
  fixtures (`mac-*.json` become catalogue-shaped)

**Interfaces:**
- Produces: the catalogue shape `{name, source, command|url}` for Tasks 2 and 3;
  `mac_divergence LOCAL_CATALOGUE MAC_CATALOGUE` (new second argument shape).

- [ ] **Step 1: Write the failing tests:** the `expected` catalogue in `tests/agent-policy.sh`
  is the 19 entries; golden files carry 19 lines / 19 tables; `bad_catalogue` cases: missing
  `source`, `source: "cli"`, connector with a command, duplicate name, `Bad_Name`, the five URL bypasses and
  the resolver-flag cases of "Hardening ported from setup-dev-mac"; update-report:
  identical catalogues → no divergence; a Mac catalogue whose `playwright` is `@0.0.90` → one
  `only here` and one `only on the Mac` line; reordered → none.
- [ ] **Step 2:** `bash tests/agent-policy.sh && bash tests/update-report.sh` FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** `./script/test` PASSES.
- [ ] **Step 5: Commit** `feat: the MCP catalogue gains source and thirteen servers`; push.

### Task 2: Local file and suspension in `agent-policy`

**Files:**
- Modify: `script/agent-policy`, `tests/agent-policy.sh`, `script/verify` only if its message
  needs the SUSPENDED text passed through (it prints `agent-policy --check` output today)

**Interfaces:**
- Consumes: Task 1's catalogue.
- Produces: `script/agent-policy --profiles CSV [--check|--suspend|--resume]` with the local
  file and suspension behaviour of Global Constraints.

- [ ] **Step 1: Write the failing tests** (existing fake sudo; `AGENT_POLICY_LOCAL` in a temp
  dir): a local `bi-toolbox` `http://127.0.0.1:5055/mcp` → drop-in equals the expected text,
  Codex file ends with the `# machine-local` line and a `[mcp_servers.bi-toolbox.identity]`
  table, `--check` exit 0; local removed → `--check` reports the drop-in as drift, install
  removes it (backup kept); the five bad local files refused with nothing written;
  `--suspend` moves both Claude files with one stamp and leaves Codex alone; `--check` prints
  the SUSPENDED line and exits 1; `--resume` installs the render (moved copy edited first is
  not restored) and removes `suspended/`; the two refusals; a local file owned by another user or
  group/world-writable is refused; the entries and diff are printed before the fake sudo runs; a
  `.new` whose bytes differ from what was shown (fake sudo tampers with it) is refused and removed;
  `--check` fails on a foreign `managed-settings.d/other.json` and on a group-writable directory.
- [ ] **Step 2:** `bash tests/agent-policy.sh` FAILS.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** `./script/test` PASSES.
- [ ] **Step 5: Commit** `feat: agent-policy installs machine-local servers and can suspend Claude Code's policy`; push.

### Task 3: `script/mcp`

**Files:**
- Create: `script/mcp`, `tests/mcp.sh`
- Modify: `script/test` (adds `mcp`)

**Interfaces:**
- Consumes: Task 2's `agent-policy` flags; Task 1's catalogue.
- Produces: the `script/mcp` surface of Global Constraints.

- [ ] **Step 1: Write the failing tests** (fake `claude`, `codex`, `curl`, `sudo`, `chezmoi`
  on PATH; `CLAUDE_CONFIG_FILE`, `CODEX_CONFIG_FILE`, `AGENT_POLICY_*` in a temp dir; a temp
  copy of the repository for `repin`): the same cases as setup-dev-mac's Task 3 (list, install
  with and without policy, versions, repin incl. scoped package and refusals), plus: `install
  playwright` calls both `claude mcp add …` and `codex mcp add playwright -- npx -y @playwright/mcp@0.0.86`;
  `install atlassian` calls `codex mcp add atlassian --url https://mcp.atlassian.com/v2/mcp`;
  `policy suspend` and `policy resume` reach `agent-policy --suspend/--resume` with the
  recorded profiles.
- [ ] **Step 2:** `bash tests/mcp.sh` FAILS.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** `./script/test` PASSES.
- [ ] **Step 5: Commit** `feat: script/mcp list, versions, repin, install and policy`; push.

### Task 4: Records

**Files:** `docs/DECISIONS.md` (`## ADR-025: The mcp command, source, machine-local servers,
suspend`, following setup-dev-mac ADR-060), `docs/OPERATIONS.md` ("Agent policy": the command,
the local file, suspend; the WSL note that Claude Code in `dev` follows the Windows policy and
its drop-ins, so a server used only in WSL also goes in setup-dev-win's local file), `README.md`,
`AGENTS.md` (only where they describe the catalogue or agent-policy), `TASKS.md` (acceptance:
the spec's checks in `dev`, including whether Claude Code in WSL reads the Windows
`managed-settings.d`).

- [ ] **Step 1: Write the records.**
- [ ] **Step 2:** `./script/test` PASSES.
- [ ] **Step 3: Commit** `docs: ADR-025, the mcp command`; push.
