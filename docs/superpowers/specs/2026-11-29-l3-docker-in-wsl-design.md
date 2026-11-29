# L3: Docker Engine in WSL, and the container substrate

Status: draft for operator approval, 2026-11-29 (builder check done). Implements phase L3 of
`2026-11-24-setup-dev-win-linux-design.md` (§7.6, §7.7, §9), as narrowed by the
operator in conversation on 2026-11-29.

## Intent

The operator works in the `dev` WSL distro on the Windows machine and needs Docker there,
used the same way as on the Mac: `docker compose` and k3d clusters from the shell. Today
`./bootstrap` refuses the `runtime-docker` profile on `--target wsl`, so there is no
Docker in WSL at all. On the Ubuntu host (BLUEBOX, `--target linux`) Docker already works.

Success: on a fresh `dev` distro, setup-dev-win's handoff (which runs this repository
with its default profiles) ends with a working rootful dockerd, the operator able to run
`docker` without sudo, and the same shared container substrate as the Mac, all checked by
`script/verify`. The same holds on BLUEBOX.

## Goals

1. `runtime-docker` works on `--target wsl`, with the same Docker Engine setup as the
   linux target (`script/docker-setup`).
2. `runtime-docker` is a **default profile on both targets**.
3. A **container substrate** on both targets, built by bootstrap after Docker: the Mac's
   `container-substrate` minus the Colima VM.
4. `script/verify` checks Docker and the substrate on both targets.

## Non-goals

- **No loopback lock for containers** (operator decision). WSL uses the same
  `/etc/docker/daemon.json` as the linux target, `{"log-driver": "local"}`, so published
  ports bind every interface inside the distro. WSL's NAT networking already keeps them off
  the LAN, and Windows reaches them as `localhost:<port>`. This supersedes the spec's §7.7
  loopback `daemon.json` and its listener checks.
- **`/etc/wsl.conf` is not touched** (operator decision: keep the Windows PATH). No
  `appendWindowsPath=false`, no `code`/`explorer` wrappers, no automount options. The file
  stays owned by setup-dev-win's cloud-init (`[boot] systemd=true`, `[user] default`).
- **Docker only inside WSL** (operator decision, 2026-11-29). No Docker Desktop and no
  Docker on the Windows side: dockerd runs in the distro, and Windows reaches published
  ports through WSL's localhost forwarding. verify fails when Docker Desktop's integration
  is found in the distro (Design §1, "One runtime").
- GPU in WSL (L4), agent policy (L5), `update-report`/`test-install` (L6).
- Rootless Docker.

## Anti-goals

- Anything that destroys the operator's images, volumes, clusters or registry cache
  without an explicit confirmation. Drift that can only be fixed by recreating an object
  is reported with the exact command, never fixed silently.
- A dockerd reachable over TCP.
- Installing Docker with the convenience script, or switching the iptables backend with a
  blind `update-alternatives`.
- A stateful service in the substrate (ADR-010/037 rule from setup-dev-mac): a network, a
  cache registry and a build cache only.

## Constraints (what exists today)

- **Docker packages and setup exist.** `apt/vendor.list` carries Docker's signed repo;
  `script/docker-setup` removes `docker.io`/`podman-docker`, writes `daemon.json`, enables
  `docker.service`, adds the user to the `docker` group, and has `--check`.
  `bootstrap` runs it in two halves around `script/apt-vendor` (ADR-016). It requires
  systemd.
- **systemd is on in `dev`.** setup-dev-win's cloud-init appends `[boot] systemd=true`
  to `/etc/wsl.conf` (`setup-dev-win/wsl/user-data.template.yaml`).
- **The WSL refusal** lives in `require_target_profiles` in `bootstrap` (runtime-docker
  and gpu-nvidia). Only runtime-docker is lifted; gpu-nvidia stays refused until L4.
- **Recorded profiles win.** When `~/.config/chezmoi/chezmoi.toml` exists, bootstrap uses
  its `[data] profiles` and refuses a `--profiles` that differs
  (`reconcile_with_chezmoi_data`). A new default therefore reaches only fresh machines.
- **Defaults are asserted in several places**: `script/lib/profiles.sh`
  (`DEFAULT_PROFILES`), `chezmoi/.chezmoi.toml.tmpl` (compared by `tests/profiles.sh` and
  `tests/chezmoi-templates.sh`), `tests/profiles.sh` and `tests/placement-policy.sh`
  (both assert runtime-docker is opt-in today), the README profile table, bootstrap's usage
  text, and ADR-008's default-profile formula cap (runtime-docker adds one formula,
  `skopeo`).
- **CI's provisioning job** runs the real `./bootstrap apply --target linux` in a plain
  `ubuntu:26.04` container with no systemd. With runtime-docker in the default it would
  stop at "systemctl not found".
- **k3d** comes from Homebrew in the `kubernetes` profile (also a default), so it exists
  only after bootstrap's "Homebrew packages" step.
- **The Mac's substrate** (`setup-dev-mac/script/container-substrate`, ADR-037) has four
  objects: the Colima VM, network `k3d-lan` (`172.30.0.0/16`), registry `shared-registry`
  created by `k3d registry create --port 127.0.0.1:5000`, and buildx builder `dev`
  (`--driver docker-container --bootstrap`). Modes: apply (default), `--dry-run`,
  `--status`, `--verify`. Overrides via `SUBSTRATE_*` variables. Images are not pinned
  there: k3d chooses the registry image and buildx the BuildKit image. This repository
  installs the latest stable of everything (ADR-011), so the port keeps that.
- **docker group membership** takes effect only in a new login session, so a first
  bootstrap run cannot use `docker` as the operator for the substrate or for verify.

## Approaches

Considered for when the substrate is built:

- **A. Bootstrap builds it, right after Docker and the Homebrew packages (chosen).** On
  Linux dockerd already runs, so there is no VM cost; the only standing cost is one small
  registry container. Every fresh machine ends complete; verify fails on drift.
- **B. Operator-run, as on the Mac.** Same script, never run automatically. Rejected: the
  Mac's reason (creating a 14 GiB VM) does not exist here, and it adds a manual step to
  every fresh install.
- **C. No substrate; k3d makes a registry per cluster.** Rejected by the operator: no
  shared cache, different networks on each machine.

For the docker-group-in-the-same-run problem: when the operator is in the `docker` group in
`/etc/group` but the current process is not yet (`id -nG`), the substrate step and verify
run their `docker`, `docker buildx` and `k3d` commands as the operator with the group
added, `sudo -u <self> -g docker --`, passing absolute paths (k3d from Homebrew's prefix),
and log that the group takes effect in the next session. Ubuntu 26.04 has no `sg` or
`newgrp`; sudo-rs supports `-g` (probe of the `dev` distro, 2026-11-29). Running as the
operator, not root, keeps buildx's builder record in the operator's home. verify uses
`sudo -n` and **passes** in that state; it fails only when the operator is not in the
group at all. Never a re-login mid-run.

## Design

### 1. Docker on the WSL target

- `require_target_profiles` refuses only `gpu-nvidia` on `--target wsl`; its message and
  ADR-016 item 5 are updated.
- `script/docker-setup` and `script/apt-vendor` already handle both targets, but Docker's
  row in `apt/vendor.list` is `linux` today and becomes `both`, or apt-vendor will not
  write the source on WSL.
- **iptables backend, detected.** Inside `script/docker-setup`, before dockerd is enabled
  (it already uses sudo there), check that the selected `iptables` works on the running
  kernel (`sudo iptables -L -n` or equivalent), on both targets. If it does not, the step
  fails (fail closed) and prints the exact `update-alternatives` command for the backend
  that does work, or says neither works; it never switches it. Bootstrap stops there;
  re-running after the fix is safe. `--check` reports the same. *(Builder's-check call.)*
- **No TCP listener.** `docker-setup --check` fails when dockerd's effective config
  (`daemon.json` `hosts`, or `-H tcp://` in the unit's ExecStart or a drop-in) names a
  `tcp://` endpoint.
- **One runtime (WSL only).** verify **fails** when Docker Desktop's WSL integration is
  present in the distro (for example `/mnt/wsl/docker-desktop*` or a `docker-desktop`
  proxy socket) or when WSL's own container runtime (`wslc`) is active: two daemons make
  `docker` and the substrate report the wrong one's state, which is ambiguous state, so it
  fails closed. setup-dev-win installs neither. Exact detection is the builder's to verify
  on the machine. *(Builder's-check call.)*
- **docker group.** Unchanged behaviour; on WSL the follow-up message says a new
  terminal tab is enough, and `wsl --terminate dev` from Windows if it is not.

### 2. runtime-docker as a default on both targets

`DEFAULT_PROFILES="core,dev,security,kubernetes,backup,runtime-docker"`, mirrored in the
chezmoi template and every assertion listed under Constraints. The ADR-008 cap check must
still pass. README's profile table marks runtime-docker default. CI's container job passes
an explicit `--profiles` without runtime-docker on every bootstrap run in that job (the
same list each time, so the recorded-profiles check never trips), and says why in a
comment. Accepted consequence: CI never runs dockerd or the substrate end to end; they are
covered by `tests/docker-setup.sh`, the new substrate tests with stubs, and the manual
machine checks. *(Builder's-check call.)*

**Existing machines** keep their recorded profiles: see "Open question for the operator".

### 3. The container substrate (`script/docker-substrate`)

A port of `setup-dev-mac/script/container-substrate` without the VM:

| Object | Name (override) | Created by |
|---|---|---|
| network | `k3d-lan` (`SUBSTRATE_NETWORK`), subnet `172.30.0.0/16` (`SUBSTRATE_NETWORK_SUBNET`) | `docker network create --subnet` |
| registry | `shared-registry` (`SUBSTRATE_REGISTRY`) on `127.0.0.1:5000` (`SUBSTRATE_REGISTRY_HOST`, `SUBSTRATE_REGISTRY_PORT`) | `k3d registry create` |
| builder | `dev` (`SUBSTRATE_BUILDER`) | `docker buildx create --driver docker-container --bootstrap` |

- Modes as on the Mac: apply (default), `--dry-run`, `--status`, `--verify` (non-zero on
  drift). Same names, defaults and variables as the Mac so clusters and docs carry over.
- **The registry binds 127.0.0.1** even though containers are not loopback-locked: it is
  unauthenticated, and on BLUEBOX any other bind exposes it to the LAN.
- **Never destroys.** A network with the wrong subnet, or a registry bound off loopback,
  is drift: apply reports it and prints the delete-and-recreate command; `--verify` fails.
- **Gating.** The network and the builder are created whenever `runtime-docker` is
  selected. The registry needs k3d, so it is created only when `kubernetes` is also
  selected; otherwise apply logs that it is skipped and why, and `--verify` does not
  check it. *(Builder's-check call.)*
- **Subnet clash.** Before creating the network, apply checks the host's routes
  (`ip route`) for an overlap with the subnet; an overlap fails the step with the
  conflicting route and the `SUBSTRATE_NETWORK_SUBNET` override. An existing network
  with another subnet is drift, as above. *(Builder's-check call.)*
- **Clusters are project-owned, as on the Mac.** Nothing creates a cluster. A project's
  `k3d.yaml` joins the substrate with `network: k3d-lan` and
  `registries: {use: [k3d-shared-registry:5000]}`; k3d connects the registry to the
  cluster's network itself, so the registry is not attached to `k3d-lan` at creation (the
  Mac does the same). `docs/OPERATIONS.md` carries the example and the Mac's advice
  (cluster ports as `127.0.0.1:8080:80`, distinct `--cluster-cidr`/`--service-cidr`).
- bootstrap step "container substrate" runs after "Homebrew packages" and chezmoi (so k3d
  and Homebrew's PATH exist); `plan` runs `--dry-run`/`--status`.
- verify adds "container substrate" (`--verify`) under the same condition.

### 4. Documentation and records

- New ADR-018 in `docs/DECISIONS.md` (Docker on WSL, runtime-docker default, the
  substrate, the narrowing of the spec's loopback and wsl.conf items); ADR-016 item 5
  amended.
- `TASKS.md`: the two Milestone 2 items are closed; anything deferred is listed.
- README and `docs/OPERATIONS.md`: Docker on WSL, the group note, the substrate commands,
  the existing-machine step.
- setup-dev-linux and setup-dev-win need no code change; their docs are checked for
  statements that Docker is opt-in or linux-only.

## Testing

- `./script/test` with `REQUIRE_LINTERS=1 REQUIRE_CHEZMOI=1`, shfmt v3.13.1 as CI pins.
- Unit tests with stubbed `docker`, `k3d`, `iptables`, `systemctl`, following
  `tests/docker-setup.sh`: substrate apply/verify/dry-run on empty, complete and drifted
  state (wrong subnet, registry off loopback) asserting it never deletes; the TCP-listener
  refusal; iptables detection's three outcomes; the WSL refusal now only for gpu-nvidia;
  the new default everywhere it is asserted.
- On the machine (manual, recorded in OPERATIONS): `dev` gets Docker through the
  handoff, `docker compose` runs a two-service example, Windows reaches a published port
  as `localhost`, a k3d cluster uses `k3d-lan` and `shared-registry`.

## Existing machines: `--add-profiles` (operator decision)

Machines set up before this change keep their recorded profile list, so the new default
does not reach them, and bootstrap refuses a `--profiles` that differs from the record.
The operator chose a flag over a documented hand-edit, because L4 and L5 will add
profiles the same way (gpu-nvidia, ai-agents).

- `./bootstrap apply --add-profiles CSV` (also accepted by `plan`): the effective list is
  the recorded list (or, with no chezmoi config yet, the default or `--profiles` list)
  plus the named profiles, in catalogue order, without duplicates. Adding a profile
  already present is a no-op, not an error.
- Validated like `--profiles` (`validate_profiles`, `require_core_profile`,
  `require_target_profiles`), before any side effect. It only adds: removing a profile
  stays a hand-edit, because uninstalling is out of scope.
- `--add-profiles` together with `--profiles` is refused (one source of truth per run).
- The new list is written to `[data] profiles` in `~/.config/chezmoi/chezmoi.toml` before
  `chezmoi init`, since chezmoi's `prompt*Once` functions would otherwise keep the old
  value. The file is user-owned, so it is backed up first (`backup_file`) and replaced
  atomically (`atomic_write`); only that key changes. `plan` writes nothing and shows the
  list it would record.
- Tests: add to a recorded list, to a fresh machine, a duplicate, an unknown profile,
  `gpu-nvidia` on WSL (refused), with `--profiles` (refused), and that the backup exists
  and other `[data]` keys are unchanged.
- The `dev` distro's one-time step, documented in OPERATIONS and printed by the handoff
  hint where relevant: `./bootstrap apply --add-profiles runtime-docker`. BLUEBOX already
  records runtime-docker from its first handoff (to confirm on the machine).

## Left to the builder

The exact Docker Desktop / `wslc` detection, the `sg` vs `sudo` choice for the first run,
how the TCP-listener check reads the unit, and test structure.
