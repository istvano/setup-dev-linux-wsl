# L6 update-report — short design

Date: 2026-11-30. Approved by the operator in conversation. Closes TASKS "L6 update-report"
and "update-report covers the MCP catalogue pins". Spec 2026-11-24 section 7.10 and line 211
(each repo flags divergence of its MCP catalogue from the Mac copy).

**Why.** This repository installs the newest stable of almost everything (ADR-011), so most
staleness is "waiting to upgrade"; the few pinned things go stale silently. The Mac has
`script/update-report` for the same reason.

**Approaches.** (A, chosen) a read-only Bash report modelled on setup-dev-mac's, adapted to
apt + Homebrew + mise; (B) fold the checks into verify — rejected: verify must not need the
network; (C) a CI job — rejected: it cannot see the installed machine.

**Design.** `./script/update-report` — runs as the operator, never sudo, never installs,
upgrades, bumps or deletes anything; needs network. Reads the recorded profiles the way
verify does. Sections, in order:

1. **Declared but not installed**: `brew bundle check --no-upgrade` against the rendered
   Brewfile; `script/apt-base --check`; `script/apt-vendor --profiles … --target … --check`.
2. **Waiting to upgrade**: `brew outdated` limited to declared formulae; `apt list
   --upgradable` limited to packages in `apt/base.list` and the selected `apt/vendor.list`
   rows (a note says the lists are as fresh as the last `apt update`); `mise outdated`.
3. **Pinned tools**: `homebrew/brew.lock` tag against Homebrew's latest release; when newer,
   say to bump tag AND commit together (the commit `git ls-remote` gives for the tag); a
   fresh clone proves it (CI integration, `script/test-install`), since
   `script/install-homebrew` never re-clones an existing install.
4. **MCP catalogue**: each pinned package in `mcp/catalogue.json` against npm or PyPI latest
   (resolver `npx` → npm, `uvx` → PyPI; scoped npm names encoded); and divergence from
   setup-dev-mac's `mcp/managed-settings.json` on `main` (raw.githubusercontent.com),
   comparing the ordered `serverCommand` arrays.
5. **CI toolchain**: the exact versions installed in `.github/workflows/*.yml` (shfmt,
   actionlint, gitleaks via `go install …@vX`, `CHEZMOI_VERSION=`) against their GitHub
   latest releases; GitHub Actions pinned by SHA (`uses: owner/repo@<sha> # vX`) against the
   action's latest release tag.

A source that cannot be reached prints `not checked: <what> (<why>)`; a stale pin prints a
`warn` line with the bump instruction; exit 0 unless the script itself fails (it is a
report, not a gate). No cleanup section (this repository never removes packages).

**Not:** a verify check, an auto-bump, a lock-file writer.

**Records.** ADR-022 "update-report: what an update would change, read-only"; OPERATIONS
section; README line; TASKS closes both L6 update-report items.

**Left to the builder.** HTTP and JSON helpers (curl + python3 or jq, both in the base/core
layers); fakes for curl/brew/apt/mise in tests; GitHub API unauthenticated (60 req/h) with
an optional `GITHUB_TOKEN` header when set.
