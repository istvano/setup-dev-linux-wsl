# Atlassian by URL (setup-dev-linux-wsl) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `mcp/catalogue.json` gains a URL kind of entry, and Atlassian becomes
`{name, url}`. `script/agent-policy` renders it for Claude Code (`serverUrl`) and for Codex
(`identity.url`). update-report reports it as not checked, and compares it with the Mac's
`serverUrl`.

**Architecture:**
- **`script/agent-policy`:** the Python validator accepts exactly one of `command` or `url`
  per entry. The two renderers and their parse-back expectations branch on that.
- **`script/lib/update-report.sh`:**
  - `catalogue_pins` emits a `url` row for a URL entry;
  - `mac_divergence` maps it to `{"serverUrl": …}`;
  - `script/update-report`'s MCP loop prints the not-checked line for it.

**Tech Stack:** Bash 5, Python 3.11+ (`tomllib`), jq, `tests/lib.sh`, `./script/test`.

**Spec:** `docs/superpowers/specs/2026-11-30-atlassian-direct-design.md`

## Global Constraints

- **The catalogue entry**, fifth of six, the others unchanged:
  `{ "name": "atlassian", "url": "https://mcp.atlassian.com/v2/mcp" }`
- **The Claude Code render of a URL entry**, one line in the existing format:
  `    { "serverUrl": "https://mcp.atlassian.com/v2/mcp" }`
  The rendered file stays byte for byte setup-dev-mac's `mcp/managed-settings.json`.
- **The Codex render of a URL entry**, in the file's existing table style:
  ```
  [mcp_servers.atlassian.identity]
  url = "https://mcp.atlassian.com/v2/mcp"
  ```
  It parses to `{"identity": {"url": "https://mcp.atlassian.com/v2/mcp"}}`. This is the
  documented string form (OpenAI managed-configuration: `identity = { url = "…" }`). The page
  documents no TOML syntax for a URL matcher table, so none is used.
  Ruling: plain string. If wrong, Codex disables Atlassian in WSL acceptance, and the fix is
  the render plus the golden file.
- **Codex file header comment.** "the exact executable and every argument, exactly and in
  order" becomes "the exact executable and every argument, exactly and in order, or the exact
  URL".
- **URL validation in the catalogue:**
  - the value is a printable string starting with `https://`;
  - it contains no `*` and no whitespace;
  - entry keys are exactly `{name, command}` or `{name, url}`.
- **Error messages,** each containing the quoted word:
  - both keys or neither: `keys must be exactly name and command, or name and url`;
  - not https: `url must start with https://`;
  - a star: `url must not contain a wildcard`.
- **The update-report line,** exactly: `not checked: atlassian (remote URL, no version pin)`.
  There is no network request for that entry.
- **Repository rules.**
  - `#!/usr/bin/env bash`, `set -Eeuo pipefail`.
  - shfmt `-i 2 -ci`; write `((!x))`, never `((! x))`.
  - `./script/test` passes before every commit. tests/format.sh's only accepted local failure
    is docker-setup's `((!conflicts_only))` line.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Push to
  `atlassian-direct` only.

## Review Focus

1. **A URL entry with a `command` too, or a URL with a wildcard or `http://`, is rendered
   anyway.** Each must refuse with its message and install nothing. Tests in Task 1, via
   `bad_catalogue`.
2. **The parse-back check passes vacuously for URL entries.** For example, the expected
   dicts could be built from `e["command"]` and raise `KeyError`, or skip URL entries. The
   golden files plus `tomllib`/`jq` parsing must show the exact URL in both renders. Test in
   Task 1.
3. **`catalogue_pins` dies on the URL entry.** Its jq `.command[0]` on null makes the whole
   catalogue produce zero rows: "MCP catalogue pins: none parsed" for every server. Test in
   Task 2 (fixture with a URL entry; all six rows present).
4. **The Mac comparison reports false divergence.** Here would be `{"serverUrl":…}` against
   the Mac's `{"serverUrl":…}`, or null. Test in Task 2 (`mac-identical` with the URL entry:
   empty divergence).
5. **update-report contacts npm or Atlassian for the URL entry.** Test in Task 2:
   `FAKE_CURL_LOG` has no `mcp-remote` and no `mcp.atlassian.com` line.

---

### Task 1: The catalogue and agent-policy

**Files:**
- Modify `mcp/catalogue.json`.
- Modify `script/agent-policy`: the validator, both renderers, the expected dicts, and the
  Codex header comment.
- Modify `tests/agent-policy.sh`:
  - the `expected` catalogue at lines 25-30;
  - new `bad_catalogue` cases;
  - one assertion on the parsed renders.
- Modify `tests/fixtures/agent-policy/managed-settings.json` and
  `tests/fixtures/agent-policy/requirements.toml`.

**Interfaces:**
- Produces: the catalogue entry shape `{name, url}`, used by Task 2.

- [ ] **Step 1: Write the failing tests.**
  - `expected` line 5 becomes
    `{"name":"atlassian","url":"https://mcp.atlassian.com/v2/mcp"}`.
  - Both golden files carry the Global Constraints renders.
  - New `bad_catalogue` cases, each with the existing helper's (description, regex, JSON)
    arguments:
    - a URL entry that also has `command` → `keys must be exactly`;
    - `http://mcp.atlassian.com/v2/mcp` → `must start with https://`;
    - `https://*.atlassian.com/*` → `wildcard`;
    - `https://mcp.atlassian.com/*` → `wildcard`;
    - a URL that is a number, not a string → `url must`.
  - After the byte comparison, assert:
    - `jq -r '.allowedMcpServers[4].serverUrl' "$CLAUDE_FILE"` equals the URL;
    - python `tomllib` gives `mcp_servers.atlassian.identity == {"url": URL}`.
- [ ] **Step 2: Run** `bash tests/agent-policy.sh`. **Expected:** FAIL. The catalogue line
  and the golden files differ.
- [ ] **Step 3: Implement.**
  - Change the catalogue entry.
  - Validator:
    - accept exactly one of the two key sets, and check the URL with the rules above;
    - keep the name rules for both kinds;
    - run the existing command checks only for command entries.
  - Claude renderer: a URL entry renders as `{ "serverUrl": … }` in the same `q()` style.
  - Codex renderer: a URL entry renders as the two-line table.
  - `expected_claude` and `expected_codex` branch the same way.
  - Update the header comment.
- [ ] **Step 4: Run** `./script/test`. **Expected:** PASS.
- [ ] **Step 5: Commit** `feat: agent-policy allows MCP servers by URL; Atlassian by URL` and
  push.

### Task 2: update-report

**Files:**
- Modify `script/lib/update-report.sh` (`catalogue_pins`, `mac_divergence`).
- Modify `script/update-report`: the MCP loop, around line 359.
- Modify `tests/update-report.sh`:
  - lines 25-31, 238, the MCP section around 435;
  - the fixtures in `tests/fixtures/update-report/` (`catalogue.json` and the five `mac-*.json`).

**Interfaces:**
- Consumes: Task 1's `{name, url}` entry.
- Produces:
  - `catalogue_pins` prints `url<TAB><name><TAB>` (empty version) for a URL entry, and
    unchanged rows for command entries;
  - `mac_divergence` maps a here-side URL entry to `{"serverUrl": <url>}`;
  - in the loop, `url)` calls `not_checked "$package" 'remote URL, no version pin'` and
    `continue`s, placed before the `*)` branch.

- [ ] **Step 1: Write the failing tests.**
  - **Fixtures.** In every fixture under `tests/fixtures/update-report/`, the Atlassian entry
    becomes the URL form:
    - `catalogue.json` uses `{name, url}`;
    - the `mac-*.json` files use `{"serverUrl": "https://mcp.atlassian.com/v2/mcp"}`;
    - in `mac-reordered.json`, `mac-argdiff.json`, `mac-extra.json` and `mac-missing.json`,
      keep each file's purpose.
  - **The `catalogue_pins` expectation:**
    - the `npm mcp-remote 0.17.2` row becomes `$'url\tatlassian\t'`;
    - the real-catalogue count still equals `jq length`.
  - **`mac_divergence`:**
    - `identical` and `reordered` stay empty with the URL entry present;
    - a new case: here has the URL and the Mac file has `https://mcp.atlassian.com/v1/mcp`,
      giving `only here: {"serverUrl":"https://mcp.atlassian.com/v2/mcp"}` and
      `only on the Mac: {"serverUrl":"https://mcp.atlassian.com/v1/mcp"}`.
  - **Line 238:** build the fake Mac file with
    `map(if .url then {serverUrl: .url} else {serverCommand: .command} end)`.
  - **Full-report run:**
    - `has 'not checked: atlassian (remote URL, no version pin)'`;
    - `has 'MCP catalogue matches setup-dev-mac'`;
    - `$T/curl.log` contains neither `mcp-remote` nor `mcp.atlassian.com`. Use the file's
      existing refute helper or `grep -q` with `fail`.
- [ ] **Step 2: Run** `bash tests/update-report.sh`. **Expected:** FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run** `./script/test`. **Expected:** PASS.
- [ ] **Step 5: Commit** `feat: update-report reports a URL catalogue entry as not checked`
  and push.

### Task 3: Records

**Files:**
- Modify `docs/DECISIONS.md`: a new `## ADR-023: Atlassian by URL; mcp-remote removed`.
- Modify `docs/OPERATIONS.md`:
  - the agent-policy "Effect on existing servers" paragraph, around line 427;
  - "Adding a catalogue server".
- Modify `TASKS.md`: an operator acceptance item.
- Modify `README.md` and `AGENTS.md`: only where they describe the catalogue as commands
  only.

- [ ] **Step 1: Write the records.**
  - **ADR-023:**
    - It follows setup-dev-mac ADR-059.
    - The catalogue now has two entry kinds and the URL rules.
    - The Codex render, and the plain-string ruling with its source.
    - update-report's not-checked line.
    - The mcp-remote review, in one paragraph.
    - The 2027-03-01 date.
    - It supersedes ADR-019 point 1 only where point 1 says every entry is an exact command.
  - **OPERATIONS:**
    - "every HTTP/SSE server (the catalogue has no `serverUrl` entries)" becomes "every
      HTTP/SSE server outside the catalogue".
    - The Codex sentence: "and its executable and args match exactly, or its URL matches
      exactly".
    - Migration:
      - Claude Code: `claude mcp add --transport http -s user atlassian https://mcp.atlassian.com/v2/mcp`,
        then `claude mcp login atlassian`.
      - Codex: `codex mcp add atlassian --url https://mcp.atlassian.com/v2/mcp`, then
        `codex mcp login atlassian`.
      - Remove the old mcp-remote entries first (`claude mcp remove atlassian`,
        `codex mcp remove atlassian`).
      - Delete `~/.mcp-auth` after both logins work.
  - **TASKS acceptance item:**
    - `./bootstrap apply --target wsl` installs both policy files;
    - both clients sign in;
    - a Codex session lists the Atlassian tools.
- [ ] **Step 2: Run** `./script/test` (PASS), then `git grep -n mcp-remote -- ':!docs/superpowers'`.
  **Expected:** only ADR-023's history lines and ADR-019's original text.
- [ ] **Step 3: Commit** `docs: ADR-023, Atlassian by URL` and push.
