# llm-relay for containers — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `llm-relay` also listens on the Docker `bridge` and `k3d-lan` gateway addresses, so
`host.docker.internal` and `host.k3d.internal` reach LM Studio.

**Architecture:** A small change to one file, `chezmoi/dot_local/bin/executable_llm-relay`:
- find the two gateway addresses;
- start one socat per address and stop them together.

`tests/llm-relay.sh` gains fake `docker` and `socat` cases.

**Tech Stack:** Bash 5, socat, docker CLI, `tests/lib.sh`.

**Spec:** `docs/superpowers/specs/2026-12-01-llm-relay-containers-design.md`

## Global Constraints

- **Networks:** `bridge` and `${SUBSTRATE_NETWORK:-k3d-lan}`. Each gateway comes from
  `docker network inspect <name> -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}'`, IPv4 only.
- **Which gateways are bound:**
  - only a private IPv4 address (10/8, 172.16/12, 192.168/16) is bound;
  - anything else is skipped with a warning that names it;
  - each address is bound once;
  - a missing network, or a docker that is unavailable, skips that address silently, which
    can leave loopback only.
- **Listener:** each address gets
  `socat TCP-LISTEN:<port>,bind=<addr>,reuseaddr,fork EXEC:"<self> --pump <port>"`. Never
  `0.0.0.0`, and never a listener without `bind=`.
- **Stopping:** Ctrl+C (INT/TERM) stops every socat. If one socat exits, the rest are
  stopped and the script exits non-zero.
- **Start-up output:** one line per address, then one line naming
  `host.docker.internal` (with `--add-host=host.docker.internal:host-gateway`) and
  `host.k3d.internal`.
- **Unchanged:** `--check`, `--pump`, the port rule, the Windows half.
- **Repository rules:**
  - `set -Eeuo pipefail`, shfmt `-i 2 -ci`, `((!x))`;
  - `./script/test` passes before every commit; the only accepted local skip on macOS is
    `dpkg-query`;
  - commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`;
  - push to `llm-relay-containers` only.

## Review Focus

1. **A bad gateway value** (`0.0.0.0`, `8.8.8.8`, `fd00::1`) must never be bound. Test in
   Task 1.
2. **One socat exits.** No socat may be left running, and the exit status must be non-zero.
   Test in Task 1.
3. **docker missing or refusing** gives loopback only, and the relay keeps going without
   aborting. Test in Task 1.

---

### Task 1: The gateway listeners

**Files:** modify `chezmoi/dot_local/bin/executable_llm-relay` and `tests/llm-relay.sh`.

- [ ] **Step 1: Write the failing tests.**
  - **Fakes:**
    - a fake `docker` on PATH prints a gateway per network from env vars, or exits 1;
    - a fake `socat` writes its argv to a file named after its `bind=` value, then sleeps,
      or exits 1 if its address equals `FAIL_ADDR`.
  - **Two gateways.** With `bridge` → `172.17.0.1` and `k3d-lan` → `172.30.0.1`, socat runs
    for `127.0.0.1`, `172.17.0.1` and `172.30.0.1`, each with `reuseaddr,fork` and
    `EXEC:...--pump <port>`. The output names `host.docker.internal` and
    `host.k3d.internal`. Stop the backgrounded relay with SIGINT, then assert that no fake
    socat is still running.
  - **Bad values.** `0.0.0.0`, `8.8.8.8` and `fd00::1` are never bound. A warning names
    each. The same address on both networks is bound once.
  - **docker unusable.** docker exits 1, or is absent from PATH: there is exactly one socat,
    on `127.0.0.1`.
  - **One listener fails.** With `FAIL_ADDR=172.30.0.1`, the relay exits non-zero and no
    fake socat is still running.
  - **Still passing.** The existing loopback and `refute_match` assertions still pass.
- [ ] **Step 2:** run `bash tests/llm-relay.sh`. It must FAIL.
- [ ] **Step 3: Implement.**
  - Start each socat in the background.
  - `trap` INT, TERM and EXIT to kill the children.
  - `wait -n`, then stop the rest and exit with the status of the one that ended.
  - Update the usage text, and the comment block's "loopback only" wording.
- [ ] **Step 4:** run `./script/test`. It must PASS.
- [ ] **Step 5: Commit** `feat: llm-relay listens on the Docker gateways for host.docker.internal and host.k3d.internal`
  and push.

### Task 2: Records

**Files:**
- Modify `docs/DECISIONS.md`: a new `## ADR-024: llm-relay serves containers through the Docker gateways`.
- Modify `docs/OPERATIONS.md`, section "LM Studio from WSL: llm-relay".
- Modify `TASKS.md`. The W7 line splits in two: the LM Studio half, done by this PR with
  acceptance pending; and backup and runbooks, still open.

- [ ] **Step 1: Write the records.**
  - **ADR-024:**
    - Why: a container's loopback is its own.
    - Approaches A, B and C, with A chosen.
    - The private-address rule.
    - The exposure: the addresses exist only inside the VM, and every container on those
      bridges can reach LM Studio, which is the intent.
    - It amends ADR-013.
  - **OPERATIONS:**
    - the Docker form: `--add-host=host.docker.internal:host-gateway`, then
      `http://host.docker.internal:1234/v1`;
    - the k3d form: `http://host.k3d.internal:1234/v1`;
    - the spec's acceptance commands.
- [ ] **Step 2:** run `./script/test`. It must PASS.
- [ ] **Step 3: Commit** `docs: ADR-024, llm-relay for containers` and push.
