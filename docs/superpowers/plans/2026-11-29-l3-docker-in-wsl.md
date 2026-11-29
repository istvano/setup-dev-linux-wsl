# L3: Docker in WSL and the Container Substrate — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Docker Engine works on `--target wsl` as on `--target linux`, `runtime-docker` is a default profile, bootstrap builds the Mac's container substrate (network, registry, builder) on both targets, `--add-profiles` brings the new profile to machines already set up, and `script/verify` checks it all.

**Architecture:** Lift the WSL refusal and reuse `script/docker-setup` (plus iptables-backend and TCP-listener checks). A new `script/docker-substrate` ports `setup-dev-mac/script/container-substrate` without the Colima VM. Two helpers in `script/lib/common.sh` run Docker commands through `sudo -u <self> -g docker` until the new group membership is active. Bootstrap gains `--add-profiles` and a "container substrate" step; verify gains Docker-usability, one-runtime and substrate checks.

**Tech Stack:** Bash 5 (`set -Eeuo pipefail`), Docker Engine and buildx, k3d (from Homebrew), chezmoi, shell tests with fakes on PATH (`tests/lib.sh`), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-29-l3-docker-in-wsl-design.md`

## Global Constraints

- Bash scripts start `#!/usr/bin/env bash` and `set -Eeuo pipefail`; source `script/lib/common.sh` for `log`/`warn`/`die`/`success`/`command_exists`/`require_value`/`backup_file`/`atomic_write`.
- Format with CI's shfmt **v3.13.1**: `shfmt -d -i 2 -ci` (CI runs that version; a newer local shfmt may differ). shellcheck clean.
- Gate: `REQUIRE_LINTERS=1 REQUIRE_CHEZMOI=1 ./script/test` must pass; new test files are added to `TESTS` in `script/test`.
- Tests never need root, Docker, k3d or Ubuntu: fakes on PATH, as `tests/docker-setup.sh` does.
- Never run as root (`require_not_root`); elevate per command with `sudo`.
- Fail closed: an ambiguous or unsafe state stops with a message naming the fix.
- Nothing is deleted automatically: no `docker network rm`, `docker rm`, `k3d registry delete`, `docker buildx rm` in any script (refuted by a test).
- No `curl|sh`, no `tcp://` daemon listener, no image pins (ADR-011: latest stable).
- Substrate names and defaults are exactly the Mac's: network `k3d-lan` subnet `172.30.0.0/16`, registry `shared-registry` (container `k3d-shared-registry`) on `127.0.0.1:5000`, builder `dev`; overrides `SUBSTRATE_NETWORK`, `SUBSTRATE_NETWORK_SUBNET`, `SUBSTRATE_REGISTRY`, `SUBSTRATE_REGISTRY_HOST`, `SUBSTRATE_REGISTRY_PORT`, `SUBSTRATE_BUILDER`.
- `/etc/docker/daemon.json` stays `{"log-driver": "local"}` on both targets; `/etc/wsl.conf` is not touched.
- New default: `DEFAULT_PROFILES="core,dev,security,kubernetes,backup,runtime-docker"`.
- gpu-nvidia stays refused on `--target wsl`.
- Commit after each task; messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Do not push.

## Review Focus

1. **First run, group not yet active.** The operator was just added to `docker`; `docker` as the operator fails in this process. Substrate apply and verify must still succeed (through `sudo -u <self> -g docker`), never as root, and verify must not prompt for a password. Tests in Tasks 5 and 6.
2. **A machine already set up with recorded profiles.** `--add-profiles runtime-docker` must change only `[data] profiles` in `chezmoi.toml`, keep a backup, leave every other key, and the next plain `apply` must use the new list. Tests in Task 4.
3. **Re-running apply on a complete or drifted substrate.** A second apply changes nothing; a wrong subnet or an off-loopback registry is reported with the fix and exits 1 without deleting anything. Tests in Task 5.
4. **The registry stopped after a WSL/host restart.** Apply starts it; verify fails while it is stopped. Test in Task 5.
5. **CI's systemd-less container.** Every bootstrap run in the provisioning job passes the same explicit `--profiles` without runtime-docker, so neither systemd nor the recorded-profiles check trips. Asserted in Task 3.

---

### Task 1: Allow runtime-docker on `--target wsl`

**Files:**
- Modify: `bootstrap` (`require_target_profiles`, ~line 132)
- Modify: `apt/vendor.list` (docker row, target column `linux` → `both`)
- Test: `tests/bootstrap.sh` (~lines 75-90), `tests/apt-vendor.sh` (~line 189)

**Interfaces:** Produces: `require_target_profiles` refuses only `gpu-nvidia` on wsl, message exactly `gpu-nvidia is for --target linux for now; GPU inside WSL arrives with milestone L4 (TASKS.md).`

- [ ] **Step 1: Update the tests first.** In `tests/bootstrap.sh`, the refusal loop runs only for `gpu-nvidia` and asserts the new message; add a case asserting `plan --target wsl --profiles core,runtime-docker` does NOT print `is for --target linux` (it may fail later for unrelated fixture reasons; assert only the absence of the refusal text). In `tests/apt-vendor.sh`, change the "linux-only repository is skipped on wsl" case to `--profiles gpu-nvidia --target wsl` asserting `nvidia-container-toolkit.sources` is not written, and add a case: `--profiles runtime-docker --target wsl` writes `docker.sources`.
- [ ] **Step 2:** `bash tests/bootstrap.sh; bash tests/apt-vendor.sh` — expected FAIL (refusal still present; docker not written on wsl).
- [ ] **Step 3: Implement.** In `require_target_profiles` loop over `gpu-nvidia` only, with the message above; update the comment above it. Set the docker row's target column to `both` in `apt/vendor.list`.
- [ ] **Step 4:** Same two tests — expected PASS.
- [ ] **Step 5: Commit** `feat: allow runtime-docker on the wsl target`.

### Task 2: docker-setup checks the iptables backend and refuses a TCP listener

**Files:**
- Modify: `script/docker-setup`
- Test: `tests/docker-setup.sh` (add fakes `iptables`, `update-alternatives`, extend `systemctl` with `cat`)

**Interfaces:**
- Produces in `script/docker-setup`: `iptables_works` (0 when `sudo iptables -L -n` succeeds), `daemon_tcp_endpoints` (prints each `tcp://` endpoint found in `$DAEMON_JSON` `"hosts"` or in `systemctl cat docker` `ExecStart` lines; prints nothing when none).
- Env overrides for tests: none new; fakes on PATH.

Behaviour:
- Machine facts (probe of the `dev` distro, 2026-11-29): before Docker is installed there is **no iptables binary at all** and `update-alternatives --query iptables` prints nothing; `docker-ce` depends on `iptables`, so apt-vendor installs it. Kernel 6.18 WSL2 has `CONFIG_NF_TABLES=y`, `NFT_COMPAT`, `IP_NF_IPTABLES`, `BRIDGE_NETFILTER` as modules. So: no `iptables` on PATH at apply time → `die "iptables is not installed; docker-ce depends on it. Re-run ./bootstrap apply."`; `--check` → `drift: iptables is not installed`. An empty `update-alternatives` answer means the current backend is `iptables-nft` (Ubuntu's default).
- **apply**, after daemon.json and before `systemctl enable --now docker`: if `iptables_works` fails, try the other backend's binary (`iptables-legacy` when the current is nft, `iptables-nft` otherwise; read the current one from `update-alternatives --query iptables` `Value:` line). If the other works: `die` with `iptables (<current>) does not work on this kernel; <other> does. Switch it, then re-run: sudo update-alternatives --set iptables /usr/sbin/<other>`. If neither works: `die` with `Neither iptables-nft nor iptables-legacy works on this kernel; Docker cannot set up its networks.` Never call `update-alternatives --set` itself.
- **--check** adds `drift: iptables (<current>) does not work on this kernel` and `drift: dockerd listens on <endpoint>; remove it (no TCP listener)` for each endpoint; apply also dies on a TCP endpoint before enabling.
- On `--target wsl` (detect with `detect_target`), the group-added warning ends `Open a new terminal tab; if docker still says permission denied, run 'wsl --terminate <distro>' from Windows.` using `$WSL_DISTRO_NAME` (fallback `dev`).

- [ ] **Step 1: Write failing tests** in `tests/docker-setup.sh`: (a) fake `iptables` exits 1, fake `iptables-legacy` exits 0, `update-alternatives --query` prints `Value: /usr/sbin/iptables-nft` → apply exits non-zero, output contains `sudo update-alternatives --set iptables /usr/sbin/iptables-legacy`, and `$LOG` has no `update-alternatives --set` and no `systemctl enable`; (b) both fail → output contains `Neither iptables-nft nor iptables-legacy works`; (c) iptables works → existing happy-path assertions still hold; (c2) no `iptables` on the fake PATH → apply fails with `iptables is not installed` and `--check` prints `drift: iptables is not installed`; (c3) fake `update-alternatives --query` prints nothing and `iptables` fails while `iptables-legacy` works → the message names `/usr/sbin/iptables-legacy`; (d) `daemon.json` `{"log-driver":"local","hosts":["tcp://0.0.0.0:2375"]}` → `--check` exits 1 with `listens on tcp://0.0.0.0:2375`; (e) fake `systemctl cat docker` printing `ExecStart=/usr/bin/dockerd -H fd:// -H tcp://127.0.0.1:2375` → `--check` reports `tcp://127.0.0.1:2375`; (f) `refute_match 'update-alternatives --set' ` against lines of the script that are not inside a message string — implement as: `grep -n 'update-alternatives --set' "$SCRIPT"` lines must all contain `die` or `printf`/`echo`.
- [ ] **Step 2:** `bash tests/docker-setup.sh` — expected FAIL.
- [ ] **Step 3: Implement** the two functions and the behaviour above. Note `daemon_json_matches` must keep accepting extra keys, so a `hosts` key passes it and is caught only by `daemon_tcp_endpoints`.
- [ ] **Step 4:** `bash tests/docker-setup.sh` — PASS.
- [ ] **Step 5: Commit** `feat: docker-setup checks the iptables backend and refuses a TCP listener`.

### Task 3: runtime-docker becomes a default profile

**Files:**
- Modify: `script/lib/profiles.sh` (`DEFAULT_PROFILES`), `chezmoi/.chezmoi.toml.tmpl` line 10 default list, `bootstrap` usage comment (line 9), `README.md` profile table row `runtime-docker` (`no` → `yes`, drop "`--target linux` only for now"), `.github/workflows/validate.yml` provisioning job
- Test: `tests/profiles.sh` (~line 61), `tests/placement-policy.sh` (~lines 417-430, 480-482), `tests/render-brewfile.sh` (cap still 70)

**Interfaces:** Produces `DEFAULT_PROFILES="core,dev,security,kubernetes,backup,runtime-docker"`.

- [ ] **Step 1: Tests first.** `tests/profiles.sh`: remove runtime-docker from the "must be opt-in" loop and add `[[ ",$DEFAULT_PROFILES," == *,runtime-docker,* ]] || fail "runtime-docker must be a default"`. `tests/placement-policy.sh`: add an assertion that every `./bootstrap apply` line in `.github/workflows/validate.yml`'s provisioning job carries `--profiles core,dev,security,kubernetes,backup` (no runtime-docker), and that the job has a comment containing `no systemd`. Keep the existing formula-availability assertion (it already includes runtime-docker).
- [ ] **Step 2:** `bash tests/profiles.sh; bash tests/placement-policy.sh; bash tests/chezmoi-templates.sh` — expected FAIL.
- [ ] **Step 3: Implement** the default in the four places; in `validate.yml` add `--profiles core,dev,security,kubernetes,backup` to every `./bootstrap apply` in the `ubuntu:26.04` container job (first apply, second apply, idempotency runs) with one comment: `# runtime-docker is a default, but dockerd needs systemd and this container has no systemd; Docker is covered by tests/docker-setup.sh and tests/docker-substrate.sh.`
- [ ] **Step 4:** the three tests plus `bash tests/render-brewfile.sh` — PASS (default render is 56 formulae, cap 70).
- [ ] **Step 5: Commit** `feat: runtime-docker is a default profile on both targets`.

### Task 4: `bootstrap --add-profiles`

**Files:**
- Modify: `bootstrap` (option parsing, `usage_text`, header comment, `reconcile_with_chezmoi_data`, a new `record_added_profiles`)
- Test: `tests/bootstrap.sh`

**Interfaces:**
- Produces: option `--add-profiles CSV`; function `merge_profiles BASE ADD` printing BASE in its own order followed by each profile of ADD not already in it, in ADD's order, as CSV (keeps the recorded order, so only the end of the line changes); function `record_added_profiles` (apply only) rewriting the single `profiles = [...]` line under `[data]` in `$CHEZMOI_CONFIG`.

Behaviour:
- `--add-profiles` with `--profiles` → `die "Use --profiles or --add-profiles, not both."`.
- Validated with `validate_profiles` (the ADD list itself), then the merged list goes through `validate_profiles`, `require_core_profile`, `require_target_profiles` before any step.
- With a recorded config: base = recorded list. Without one: base = `DEFAULT_PROFILES`, and the merged list is what the first `chezmoi init` gets (no file to rewrite).
- If the merged list equals the base, log `Profiles already include <add>; nothing to record.` and continue normally.
- Otherwise (apply, recorded config): `backup_file "$CHEZMOI_CONFIG"` (log the path), then rewrite via `atomic_write` replacing only the `profiles = ` line in the `[data]` section with `profiles = ["core", "dev", ...]` (TOML array of double-quoted strings, `", "` separator, same as `toToml` renders). Done after the guards and before step 1. `plan` logs `Would record profiles: <merged>` and writes nothing.
- `reconcile_with_chezmoi_data` must use the merged list as `profiles` after reading the record (so the conflict check does not fire for `--add-profiles`).

- [ ] **Step 1: Failing tests** in `tests/bootstrap.sh` inside the existing "recorded chezmoi config" block (~line 118: guarded by `command -v chezmoi`, it runs the real `chezmoi init --promptDefaults` into `$HOME_T`, so the recorded list is the default `core,dev,security,kubernetes,backup,runtime-docker` after Task 3; for the add cases first rewrite that file's profiles line to `["core", "dev", "security", "kubernetes", "backup"]` with sed, mimicking a machine set up before this change, and use `ai-agents` or `runtime-docker` as the added profile): (a) `plan --add-profiles runtime-docker` prints `Would record profiles: core,dev,security,kubernetes,backup,runtime-docker` and leaves the file byte-identical; (b) `merge_profiles "core,dev,ai-agents" "runtime-docker,core"` → `core,dev,ai-agents,runtime-docker` (recorded order kept, `ai-agents` stays before the addition) (source the function, or test through plan output); (c) `--add-profiles nope` fails with `Unknown profile: nope`; (d) `--add-profiles gpu-nvidia` on the wsl fixture fails with the Task 1 message; (e) `--profiles core --add-profiles dev` fails with `Use --profiles or --add-profiles, not both.`; (f) for the apply path, test `record_added_profiles` directly on a copy of the fixture: afterwards exactly one line differs (`diff` shows only the profiles line), the new line is `profiles = ["core", "dev", "security", "kubernetes", "backup", "runtime-docker"]`, and a `chezmoi.toml.backup.*` exists with the original content; (g) adding an already-present profile writes nothing and makes no backup.
- [ ] **Step 2:** `bash tests/bootstrap.sh` — FAIL.
- [ ] **Step 3: Implement** as specified. Keep the rewrite to the `[data]` section's `profiles = ` line (awk tracking the current `[section]`); die if that line is not found exactly once (`Cannot find [data] profiles in $CHEZMOI_CONFIG; edit it by hand.`).
- [ ] **Step 4:** `bash tests/bootstrap.sh` — PASS.
- [ ] **Step 5: Commit** `feat: bootstrap --add-profiles appends to the recorded profiles`.

### Task 5: Docker-group helpers and `script/docker-substrate`

**Files:**
- Modify: `script/lib/common.sh` (two helpers)
- Create: `script/docker-substrate` (executable)
- Create: `tests/docker-substrate.sh`; Modify: `script/test` (`TESTS` gains `docker-substrate` after `docker-setup`)

**Interfaces:**
- Produces in `common.sh`:
  - `docker_group_state [USER]` → prints `active` when `id -nG` (current process) contains `docker`; `pending` when `getent group docker` lists USER (default `$(id -un)`) but the process lacks it; `absent` otherwise. Always returns 0.
  - `docker_group_run CMD [ARG...]` → `active`: runs `"$@"`; `pending`: runs `sudo -u "$user" -g docker -- "$@"` (with `-n` added when `DOCKER_GROUP_NONINTERACTIVE=1`); `absent`: prints `<user> is not in the docker group; run ./bootstrap apply.` to stderr and returns 1. CMD should be an absolute path when it comes from Homebrew (callers resolve with `command -v` first).
  - Why not `sg`: Ubuntu 26.04 ships neither `sg` nor `newgrp` (its `login` package comes from util-linux), probe of 2026-11-29. `sudo -u <self> -g <group>` works on its sudo-rs 0.2.13 (`id` showed the group as primary), and keeps the operator's HOME, which matters because buildx records builders under `~/.docker/buildx`. `sudo docker` would run as root and record the builder in root's home, so it is not used.
- Produces `script/docker-substrate` with modes: (none)/`apply`, `--dry-run`, `--status`, `--verify`, and `--check` (= `--verify`, for bootstrap's `run_step` in plan mode); option `--profiles CSV` (required). Exit codes: 0 ok; 1 drift/failure. Constants and overrides exactly as in Global Constraints.

Behaviour (mirror the Mac's functions `network_exists`, `network_subnet`, `registry_container`, `registry_container_name`, `registry_publishes_loopback`, `builder_exists`, all invoking docker through `docker_group_run`):
- `runtime-docker` not in `--profiles` → `log "runtime-docker is not selected; nothing to do."`, exit 0 (every mode). `kubernetes` absent → the registry is skipped in every mode with `log "Registry skipped: k3d comes from the kubernetes profile, which is not selected."`; `k3d` not on PATH with kubernetes selected → apply/verify fail `k3d not found; run ./bootstrap apply (Homebrew packages).`
- **apply:** network absent → check `ip -4 route show` for any route whose CIDR overlaps `$NETWORK_SUBNET` (a pure-bash `cidr_overlap A B`); overlap → exit 1 with `<route> overlaps $NETWORK_SUBNET. Pick another: SUBSTRATE_NETWORK_SUBNET=<cidr> ./script/docker-substrate`; else `docker network create --subnet "$NETWORK_SUBNET" "$NETWORK"`. Network present with another subnet → `warn` + the command `docker network rm $NETWORK && ./script/docker-substrate` and exit 1 at the end. Registry absent → `k3d registry create "$REGISTRY" --port "$REGISTRY_HOST:$REGISTRY_PORT"`; present but stopped (`docker inspect -f '{{.State.Running}}'` = false) → `docker start <name>`; present and not on loopback → warn, print `k3d registry delete $REGISTRY && ./script/docker-substrate` (or `docker rm -f <name>` when the name is the bare one, as the Mac does), exit 1 at the end. Builder absent → `docker buildx create --name "$BUILDER" --driver docker-container --bootstrap`. All objects present and right → `success "Substrate ready."` then the Mac's k3d.yaml hint (`network: k3d-lan`, `registries: use: - k3d-shared-registry:5000`, cluster ports as `127.0.0.1:8080:80`). The group state `pending` is logged once: `Using sudo -g docker: your docker group membership takes effect in the next session.`
- **--verify/--check:** read-only; one `warn` line per problem (network absent / wrong subnet, registry absent / stopped / off loopback, builder absent); exit 1 if any.
- **--dry-run:** prints the three create commands; runs no docker. **--status:** one line per object.

- [ ] **Step 1: Failing tests** `tests/docker-substrate.sh` with fakes on PATH: `docker` (state in files under `$FAKE_STATE`: networks with subnets, containers with running flag and HostIp, builders; logs every call to `$FAKE_LOG`), `k3d` (registry create writes a container `k3d-<name>` with the HostIp from `--port`), `ip` (prints routes from `$FAKE_ROUTES`), `id` (`-nG` prints `$FAKE_GROUPS`, `-un` prints `alice`), `getent` (docker group members from `$FAKE_MEMBERS`), `sudo` (logs `sudo $*`, strips `-n`, `-u USER`, `-g GROUP` and `--`, then execs the rest). Cases: (a) empty state, active group → apply creates network `k3d-lan` `172.30.0.0/16`, registry `k3d-shared-registry` HostIp `127.0.0.1` port 5000, builder `dev`; exit 0; output has `Substrate ready.`; (b) a second apply on that state → `$FAKE_LOG` has no `create`; (c) wrong subnet `10.9.0.0/16` → apply exits 1, prints `docker network rm k3d-lan`, and `$FAKE_LOG` has no `network rm`; (d) registry HostIp `0.0.0.0` → apply exits 1 and prints `k3d registry delete shared-registry`, log has no `delete`/`rm`; (e) registry stopped → apply runs `docker start k3d-shared-registry`, `--verify` before it fails with `stopped`; (f) route `172.30.5.0/24 dev eth1` and no network → apply exits 1 with `overlaps 172.30.0.0/16`, no `network create`; (g) group `pending` (FAKE_GROUPS without docker, FAKE_MEMBERS has alice) → apply succeeds and `$FAKE_LOG` shows docker calls as `sudo -u alice -g docker -- ...`, and none as `sudo docker` (root); (g2) the same with `DOCKER_GROUP_NONINTERACTIVE=1` → the calls carry `-n`; (h) group `absent` → apply exits 1 with `alice is not in the docker group`; (i) `--profiles core,dev` → `nothing to do`, no docker calls; (j) `--profiles core,runtime-docker` (no kubernetes) → network and builder created, no `k3d` call, `Registry skipped`; (k) `--dry-run` makes no docker calls; (l) `refute_match 'network rm|buildx rm|registry delete|docker rm' ` on non-message lines of the script, done as in Task 2(f); (m) `cidr_overlap` unit cases: `172.30.0.0/16` vs `172.30.255.0/24` overlap, vs `172.31.0.0/16` not, vs `0.0.0.0/0` overlap (a default route overlaps everything, so default routes are excluded from the clash scan: only routes with an explicit prefix other than `default` are considered).
- [ ] **Step 2:** `bash tests/docker-substrate.sh` — FAIL (script missing).
- [ ] **Step 3: Implement** the helpers and the script per the behaviour above; add `docker-substrate` to `TESTS`.
- [ ] **Step 4:** `bash tests/docker-substrate.sh` — PASS; `bash tests/shell-syntax.sh; bash tests/format.sh` — PASS.
- [ ] **Step 5: Commit** `feat: script/docker-substrate, the Mac's container substrate without the VM`.

### Task 6: Wire the substrate into bootstrap and Docker checks into verify

**Files:**
- Modify: `bootstrap` (step after `apply_chezmoi`; header "Order:" comment)
- Modify: `script/verify`
- Test: `tests/bootstrap.sh`, `tests/placement-policy.sh` (or a new section in `tests/docker-substrate.sh` for verify helpers)

**Interfaces:**
- Consumes: `docker_group_state`, `docker_group_run` (Task 5), `script/docker-substrate --profiles CSV [--check|--verify]`.
- Produces in `script/verify`: functions `docker_usable` (via `docker_group_run`: `docker info`, `docker compose version`, `docker buildx version`; runs with `DOCKER_GROUP_NONINTERACTIVE=1`; on `pending` prints `docker group membership is pending; it takes effect in the next session.` and returns 0 when the commands succeed, and also returns 0 with `not checked: needs sudo (run verify from a new session)` when `sudo -n` is refused, since a standalone verify in a new session has the group active anyway), `single_container_runtime` (WSL only; fails when `$DOCKER_DESKTOP_MARKER` (default `/mnt/wsl/docker-desktop`) exists, when `DOCKER_HOST` is set to anything but `unix:///var/run/docker.sock`, when `docker context show` is not `default`, or when WSL's own container runtime has running containers: `$WSLC_EXE` (default `/mnt/c/Program Files/WSL/wslc.exe`; skipped with a log line when not executable) run as `timeout 15 "$WSLC_EXE" list --quiet` prints any container ID. `wslc` ships with WSL 3 (`wslc 3.0.5.0` on the machine, 2026-11-29), so its presence alone is normal; only running containers count. A timeout or error from it is logged and not a failure. The message names what was found, says two runtimes make `docker` and the substrate report only one of them, and names `wslc.exe list` / `wslc.exe stop` for the wslc case).

- [ ] **Step 1: Failing tests.** bootstrap: `assert_match 'run_step "container substrate" "\$ROOT/script/docker-substrate" --profiles "\$profiles"' bootstrap`, and an order assertion that this line comes after `apply_chezmoi` and before the `plan` early exit (so `plan` runs its `--check`). verify: assert `script/verify` contains checks labelled `Docker usable as` and `container substrate`, the substrate check guarded by runtime-docker, and `single container runtime` guarded by `target == wsl`; behaviour test of `single_container_runtime` with a temp `DOCKER_DESKTOP_MARKER` (exists → returns 1 with `Docker Desktop`), `DOCKER_HOST=tcp://x` → 1, fake `docker context show` → `desktop-linux` → 1, fake `WSLC_EXE` printing a container ID → 1 with `wslc`, fake `WSLC_EXE` printing nothing → 0, `WSLC_EXE` pointing at a missing file → 0, all clean → 0 (source the functions from verify, or extract them to `common.sh` if verify cannot be sourced; the builder's call).
- [ ] **Step 2:** tests — FAIL.
- [ ] **Step 3: Implement.** In bootstrap, after `apply_chezmoi` and before the plan exit: `run_step "container substrate" "$ROOT/script/docker-substrate" --profiles "$profiles"`; update the "Order:" header to `... chezmoi, container substrate, verify`. In verify, inside the existing runtime-docker block, add `check "Docker usable as $(id -un)" docker_usable` and `check "container substrate" "$ROOT/script/docker-substrate" --profiles "$profiles" --verify`; add `check "single container runtime" single_container_runtime` under `[[ "$target" == wsl ]]` when runtime-docker is selected.
- [ ] **Step 4:** `REQUIRE_LINTERS=1 REQUIRE_CHEZMOI=1 ./script/test` — PASS.
- [ ] **Step 5: Commit** `feat: bootstrap builds the container substrate; verify checks Docker`.

### Task 7: Documentation and records

**Files:**
- Modify: `docs/DECISIONS.md` (new ADR-018; amend ADR-016 item 5), `TASKS.md`, `README.md`, `docs/OPERATIONS.md`, `docs/ARCHITECTURE.md` if it lists bootstrap steps
- Check (no code change expected): `../setup-dev-linux/docs/*.md`, `../setup-dev-linux/README.md`, `../setup-dev-win/docs/*.md` for statements that Docker in WSL is refused or that runtime-docker is opt-in; list any found in the report rather than editing another repository.
- Test: `tests/placement-policy.sh` (README table and doc asserts that already exist must keep passing)

Content to cover (facts from the spec; wording is the builder's):
- **ADR-018 "Docker in WSL, runtime-docker by default, the container substrate"** (status accepted, 2026-11-29): the operator's narrowing of spec §7.6/§7.7 (no loopback `daemon.json`, `wsl.conf` untouched, Windows PATH kept); runtime-docker default on both targets and why CI passes explicit profiles; the substrate (objects, names, registry on loopback, never deletes, gating on kubernetes, subnet-clash check, clusters project-owned with the k3d.yaml snippet); iptables detection fails closed; Docker Desktop/second endpoint fails verify; `sudo -u <self> -g docker` for the first run (no `sg` on 26.04); `--add-profiles`.
- **ADR-016 item 5:** runtime-docker now works on both targets (ADR-018); gpu-nvidia remains linux-only until L4.
- **TASKS.md:** close both Milestone 2 items; add the manual L3 acceptance (below) as the open item, including "confirm `single_container_runtime` reports a running `wslc` container (start one with `wslc.exe run -d ...`, check verify fails, remove it)".
- **README:** runtime-docker row says default `yes` and both targets; `--add-profiles` in the usage section.
- **OPERATIONS:** "Docker" section: group is root-equivalent; new tab or `wsl --terminate <distro>`; `./script/docker-substrate --status|--verify`; the k3d.yaml example and the Mac's cluster advice; existing machines: `./bootstrap apply --add-profiles runtime-docker` (the `dev` distro; BLUEBOX likely already records it — `chezmoi data | grep -A8 profiles` to check); manual L3 acceptance checklist: Docker through the handoff on a fresh `dev`, `docker compose up` of a two-service example, Windows reaches a published port at `localhost:<port>`, a k3d cluster from a `k3d.yaml` using `k3d-lan` and `shared-registry`, `./script/verify` all green.

- [ ] **Step 1:** Write the docs.
- [ ] **Step 2:** `REQUIRE_LINTERS=1 REQUIRE_CHEZMOI=1 ./script/test` — PASS.
- [ ] **Step 3: Commit** `docs: ADR-018, Docker in WSL and the container substrate`.
