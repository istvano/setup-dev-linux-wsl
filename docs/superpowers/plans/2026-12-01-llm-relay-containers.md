# llm-relay for containers — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `llm-relay` also listens on the Docker bridge gateways, so containers and k3d pods in
WSL can call LM Studio on Windows.

**Architecture:** One file, `chezmoi/dot_local/bin/executable_llm-relay`, gains three things:
- gateway discovery and validation;
- one `socat` per listen address, supervised by the script;
- `--loopback-only` and a gateway section in `--check`.

Tests extend `tests/llm-relay.sh` with fake `docker`, `socat`, `ss` and `curl`.

**Tech Stack:** Bash 5, socat, docker CLI, curl, `tests/lib.sh`.

**Spec:** `docs/superpowers/specs/2026-12-01-llm-relay-containers-design.md`

## Global Constraints

- **Gateways.** A gateway is used only if it is a dotted-quad IPv4 inside 10.0.0.0/8,
  172.16.0.0/12 or 192.168.0.0/16. Otherwise it is skipped with a warning naming it.
  `0.0.0.0`, empty and duplicates are never bound.
- **Networks.**
  - `bridge`, plus the substrate network.
  - The substrate network name comes from `SUBSTRATE_NETWORK`, else the
    `SUBSTRATE_NETWORK=` line of
    `${XDG_CONFIG_HOME:-$HOME/.config}/setup-dev-linux-wsl/substrate.env` (parsed with a
    regex, never sourced), else `k3d-lan`.
  - A name is used only if it matches `^[A-Za-z0-9][A-Za-z0-9_.-]*$`.
- **Discovery:** `docker network inspect <name> -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}'`.
- **Listener:** one per address,
  `socat TCP-LISTEN:<port>,bind=<addr>,reuseaddr,fork EXEC:"<self> --pump <port>"`. Never
  `0.0.0.0`, never a listener without `bind=`.
- **Docker unusable.** When docker is missing, not running or not accessible, or no gateway
  qualifies, the relay serves loopback only. It prints exactly one line beginning
  `containers: not reachable (` and giving the reason.
- **Start-up output:**
  - a loopback line;
  - one line per gateway: `containers: http://<addr>:<port>/v1 (<network>)`;
  - one usage line that names `--add-host=host.docker.internal:host-gateway` and
    `host.k3d.internal`.
- **`--loopback-only`:** no docker call at all, exactly one socat, bound to `127.0.0.1`.
- **`--check`:**
  - The existing Windows-side check is unchanged.
  - Then, for each gateway with a listener on `<addr>:<port>` (found with `ss`), it runs
    `curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://<addr>:<port>/v1/models`
    and prints `containers: http://<addr>:<port>/v1 answered <code>`.
  - For a gateway with no listener it prints
    `containers: http://<addr>:<port>/v1 has no relay listening`.
  - The exit status stays the Windows-side result.
- **Unchanged:** the port rule (digits, 1-65535), the Windows half, on demand.
- **Repository rules.**
  - `#!/usr/bin/env bash`, `set -Eeuo pipefail`.
  - shfmt `-i 2 -ci`; write `((!x))`.
  - `./script/test` passes before every commit. The only accepted local skip on macOS is
    `dpkg-query`.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Push to
  `llm-relay-containers` only.

## Review Focus

1. **A hostile or odd gateway value** (`0.0.0.0`, `8.8.8.8`, `172.32.0.1`, an IPv6 address,
   text) must never become a `bind=`. Test in Task 1.
2. **One socat dies** (for example, the address vanished). The others must be stopped and the
   script must exit non-zero. It must not keep running half-up. Test in Task 1 (fake socat
   that exits 1 for one address).
3. **Docker present but the user is not in the `docker` group** (permission denied). This
   must give loopback only and the one `containers: not reachable (` line. It must not abort.
   Test in Task 1.
4. **A malicious `substrate.env`** (`SUBSTRATE_NETWORK=$(rm -rf ~)`, or a name with spaces).
   It must never be executed or used. Fall back to `k3d-lan` with a warning. Test in Task 1.
5. **Ctrl+C while serving** must leave no socat behind. Test in Task 1: send SIGINT to the
   script with fake long-running socats, then assert that none is left.

---

### Task 1: Gateway listeners, `--loopback-only`, `--check` gateways

**Files:**
- Modify `chezmoi/dot_local/bin/executable_llm-relay`.
- Modify `tests/llm-relay.sh`.

**Interfaces:**
- Produces, inside the script:
  - `substrate_network` prints the network name;
  - `gateway_addresses` prints `addr<TAB>network` lines, validated and de-duplicated;
  - `private_ipv4 ADDR` returns 0 for an allowed address.
- Usage text gains `llm-relay --loopback-only [port]`.

- [ ] **Step 1: Write the failing tests** in `tests/llm-relay.sh`.
  - Use a fake `docker` on PATH that prints gateways per network from env, and can exit 1
    with "permission denied".
  - Use a fake `socat` that logs its argv to a file named after its bind address and then
    sleeps, or exits 1 when its address is in `FAIL_ADDR`.
  - Use a fake `ss` and a fake `curl`.
  - Run serve mode in the background when it has to keep running, and stop it with SIGINT.

  Assertions:
  - **Gateways:** with `bridge` → `172.17.0.1` and `k3d-lan` → `172.30.0.1`, socat is
    started three times, binding `127.0.0.1`, `172.17.0.1` and `172.30.0.1`, each with
    `reuseaddr,fork` and `EXEC:...--pump <port>`. Output has
    `containers: http://172.17.0.1:<port>/v1 (bridge)`, the k3d-lan line, and the usage line
    naming `host.docker.internal:host-gateway` and `host.k3d.internal`.
  - **Bad gateways:** `0.0.0.0`, `8.8.8.8`, `172.32.0.1`, `fd00::1` and `abc` are never
    bound, each gets a warning naming it, and a duplicate address is bound once.
  - **Docker unusable:** permission denied, or docker absent from PATH, gives one socat on
    `127.0.0.1` and exactly one `containers: not reachable (` line.
  - **`--loopback-only`:** one socat on `127.0.0.1`. The fake docker records that it was
    never called.
  - **Network name:**
    - `SUBSTRATE_NETWORK=custom` makes docker get inspected for `custom`;
    - a `substrate.env` holding `SUBSTRATE_NETWORK=$(touch "$tmp/pwned")` leaves no
      `$tmp/pwned`, and the name falls back to `k3d-lan` with a warning;
    - `SUBSTRATE_NETWORK=good-net` in `substrate.env` is used.
  - **One listener fails:** `FAIL_ADDR=172.30.0.1` makes the script exit non-zero, and no
    fake socat is still running afterwards (check with `pgrep -f` on the fake's path, or
    with pidfiles the fake writes).
  - **SIGINT:** sent to a running relay, it leaves no fake socat running.
  - **`--check`:** with fake `ss` reporting a listener on `172.17.0.1:1234` only, and fake
    `curl` printing `200`:
    - the output has `containers: http://172.17.0.1:1234/v1 answered 200`;
    - and `containers: http://172.30.0.1:1234/v1 has no relay listening`;
    - the exit status is still 0 with the ok PowerShell fake and 1 with the refused fake.
  - **Unchanged:** the existing loopback and `refute_match 'bind=0\.0\.0\.0|TCP-LISTEN:[0-9]+,fork'`
    assertions still pass.
- [ ] **Step 2:** `bash tests/llm-relay.sh`. **Expected:** FAIL.
- [ ] **Step 3: Implement** the Global Constraints in the script. Supervise the socats: start
  each in the background, `trap` INT/TERM/EXIT to kill every child, `wait -n`, then stop the
  rest and exit with the status of the one that ended.
- [ ] **Step 4:** `./script/test`. **Expected:** PASS.
- [ ] **Step 5: Commit** `feat: llm-relay also listens on the Docker bridge gateways for containers`
  and push.

### Task 2: Records

**Files:**
- Modify `docs/DECISIONS.md`: a new `## ADR-024: llm-relay serves containers through the Docker bridge gateways`.
- Modify `docs/OPERATIONS.md`: the "LM Studio from WSL: llm-relay" section.
- Modify `TASKS.md`: the W7 line splits into the LM Studio half (done by this PR, with
  acceptance pending) and backup and runbooks (open).
- Modify `README.md`: only if it describes llm-relay as loopback only.

- [ ] **Step 1: Write the records** from the spec and the code as built. Quote the exact
  output strings.
  - **ADR-024:**
    - Why: containers have their own loopback.
    - Approaches A and B, with A chosen and B as the operator-only fallback.
    - The address rules.
    - The exposure: the gateways are VM-internal, and every container on those bridges can
      reach LM Studio unauthenticated, which is the intent; `--loopback-only` opts out.
    - It amends ADR-013, whose loopback-only listener becomes the `--loopback-only` mode.
  - **OPERATIONS:**
    - the two container call forms;
    - `--loopback-only`;
    - what `--check` now prints;
    - the operator acceptance commands from the spec.
- [ ] **Step 2:** `./script/test`. **Expected:** PASS.
- [ ] **Step 3: Commit** `docs: ADR-024, llm-relay for containers` and push.
