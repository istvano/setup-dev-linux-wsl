# Operations

Runbook for installing, verifying and recovering the environment.

## Repository tests

```bash
./script/test                       # skips missing linters with a message
REQUIRE_LINTERS=1 ./script/test     # fails instead of skipping; what CI runs
```

CI pins shfmt v3.14.1, the version Homebrew installs on the host today, so
`./script/test` formats as CI does; `./script/update-report` flags a newer shfmt or
chezmoi release under `== CI toolchain ==`. shellcheck still differs: CI uses Ubuntu
24.04's apt shellcheck 0.9.0 and the host Homebrew's (0.11.0 today), and the older one
warns on things the newer accepts (SC2015). Before pushing, run CI's shellcheck:

```bash
docker run --rm -v "$PWD":/src -w /src ubuntu:24.04 bash -c 'apt-get update -qq && apt-get install -y -qq shellcheck >/dev/null && shellcheck --version && ./script/shell-files | xargs shellcheck -x'
```

Bash 5 or newer is required. Under an older bash the command stops with
`bash 5 or newer is required`.

## New machine (Linux)

On Ubuntu 26.04 x86_64, as a normal user with sudo:

```bash
git clone <this repository> ~/setup-dev-linux-wsl && cd ~/setup-dev-linux-wsl
./bootstrap plan --target linux      # read it; nothing is changed
./bootstrap apply --target linux     # chezmoi asks the questions listed below
```

On a first interactive run chezmoi asks, in this order: `Git user.name` and
`Git user.email` (skipped when `--git-name` / `--git-email` are given), the commit
signing method (`ssh`, `gpg` or `none`; default `ssh`), the signing key (default
`~/.ssh/id_ed25519.pub`; a GPG key ID for `gpg`), the directory holding work
repositories (default `~/work`) and the git email to use inside it (empty, the
default, disables the work identity). Profiles and shell are not asked: bootstrap
passes them from `--profiles` / `--shell` or their defaults. The answers are recorded
in `~/.config/chezmoi/chezmoi.toml` and never asked again.

The profile list must include `core` (it provides chezmoi, mise and uv); bootstrap
refuses a list without it before any step.

`apply` runs, in order: apt base packages, the removal of `docker.io` and
`podman-docker` (only with `runtime-docker`), signed vendor apt repositories and their
packages, the rest of the Docker setup (only with `runtime-docker`), Homebrew (a pinned
clone, never a downloaded script), the profile packages, chezmoi, the container substrate
(only with `runtime-docker`), then `script/verify`.

### Vendor apt profiles and Docker

`runtime-docker` is a default profile on both targets (ADR-018). Opt in to the others
with `--profiles`, for example
`./bootstrap apply --target linux --profiles core,dev,runtime-docker,ai-agents`.

| Profile | Gives you | Targets |
|---|---|---|
| `runtime-docker` | Docker Engine, buildx and compose, the container substrate | linux, wsl |
| `gpu-nvidia` | NVIDIA Container Toolkit, Docker `--gpus` (needs runtime-docker) | linux, wsl |
| `gpu-cuda` | CUDA toolkit from NVIDIA's repository, opt-in; no driver | linux, wsl |
| `ai-agents` | Claude Code (`claude-code`) | linux, wsl |
| `cloud-gcp` | `google-cloud-cli` | linux, wsl |
| `cloud-azure` | `azure-cli` and kubelogin | linux, wsl |

`gpu-nvidia` without `runtime-docker` is refused on both targets.

Docker, and what to know before using it:

- You are added to the `docker` group, which is root-equivalent: anyone in it can mount
  the host filesystem into a container. It takes effect in a new session; until then
  `docker` needs `sudo`. On WSL open a new terminal tab, and if `docker` still says
  permission denied run `wsl --terminate <distro>` from Windows and reopen the distro.
- On WSL, containers stay off the LAN because WSL uses NAT with `localhostForwarding`;
  Windows reaches a published port at `localhost:<port>`. There is no loopback-only
  `daemon.json` (ADR-018). Docker lives only inside the distro: no Docker Desktop, and
  `./script/verify` fails on a second endpoint (`/mnt/wsl/docker-desktop`, a non-default
  `DOCKER_HOST` or docker context, running `wslc.exe` containers).
- On the linux target published ports are reachable from the network (operator decision, ADR-016). UFW does
  not filter them, because Docker writes its own iptables rules. Bind a port to
  `127.0.0.1` in the project's compose file (`127.0.0.1:8080:80`) when it must stay
  local.
- `/etc/docker/daemon.json` is left alone when it is a JSON object whose `log-driver` is
  `local`, so extra keys survive (`sudo nvidia-ctk runtime configure --runtime=docker`
  from the `gpu-nvidia` step adds `runtimes` and is compatible). Any other file is
  replaced with `{"log-driver": "local"}`; the previous one is kept as
  `daemon.json.backup.<UTC timestamp>`, and a running docker is restarted, which stops
  its containers.
- A `docker.sources` that Docker's own instructions wrote is backed up as
  `docker.sources.<UTC timestamp>.bak` in `/etc/apt/sources.list.d/` (APT ignores the
  name) before the managed one replaces it.

### GPU containers (gpu-nvidia, gpu-cuda; ADR-020)

Add them to a machine that is already set up:

```bash
./bootstrap apply --add-profiles gpu-nvidia   # Container Toolkit + Docker's nvidia runtime; needs runtime-docker
./bootstrap apply --add-profiles gpu-cuda     # the CUDA toolkit; no driver, no Docker needed
```

Neither installs a display driver. On WSL the driver is the Windows NVIDIA driver (manual,
setup-dev-win spec 7.2); on `--target linux` it is the distro's own. `gpu-cuda` pins every
driver package from NVIDIA's CUDA repository to -1 (`/etc/apt/preferences.d/nvidia-cuda.pref`:
`cuda cuda-drivers* nvidia-driver-* nvidia-open* nvidia-headless-* nvidia-utils-*
nvidia-kernel-* libnvidia-* nvidia-container-toolkit*`), so a later `apt install cuda` cannot
pull one in and the Container Toolkit family only ever comes from `nvidia.github.io`.

`--add-profiles gpu-nvidia` restarts dockerd when the nvidia runtime is not yet loaded, which
stops running k3d and project containers; do it when nothing you need is running.

`./script/gpu-check --vendors nvidia [--container]` reports one state per vendor, for any
number of NVIDIA GPUs (built-in, desktop or external). `./script/verify` runs it without
`--container` whenever `gpu-nvidia` or `gpu-cuda` is selected.

| State | Meaning | What to do |
|---|---|---|
| `gpu nvidia: present` | Every NVIDIA GPU is visible to the distro (listed as `  <UUID>  <name>`) | Nothing |
| `gpu nvidia: absent` | No NVIDIA GPU: `note: no NVIDIA GPU present (an eGPU must be attached before WSL starts)` on wsl, `note: no NVIDIA GPU present` on linux. Passes; exit 0 | Nothing, unless you expected one: attach it, then `wsl --shutdown` |
| `gpu nvidia: stale` | wsl only. Windows sees a GPU the distro does not (`Windows sees: ...`, `This distro sees: ...`): the WSL VM started before it was attached | `Recovery: stop GPU containers, run "wsl --shutdown" in Windows, make sure the GPU is attached, then reopen the distro.` Exit 1 |
| `gpu nvidia: failed` | followed by `failed: <reason>` and the tool output, indented: a driver or permission fault, `nvidia-smi.exe` not runnable (interop off, no Windows driver), an interop call that timed out, Windows and the distro disagreeing, or on linux a driver that is not loaded (the distro's own setup, never this repository). Exit 1 | Fix what the reason names |

A failure to list the display adapters prints `gpu nvidia: failed` then `failed: <message>`;
an unknown vendor prints only `failed: unknown GPU vendor <name>`.

After the vendor lines, adapters no requested vendor covers are named:
`note: other GPUs (not used by containers): Intel(R) Graphics`. With a CUDA toolkit installed,
a toolkit newer than the driver's CUDA version prints `note: CUDA toolkit X.Y is newer than
the driver supports (Z.W); update the NVIDIA driver`; it is a note, never a failure.
`--container` runs `docker run --rm --gpus all ubuntu:26.04 nvidia-smi -L` and prints
`container sees the same GPUs: <name> (<UUID>), ...`, or `failed:` when the container sees
different GPUs or does not run. With the state not `present` it prints
`note: container check skipped (no GPU)` or `(not every GPU vendor is present)`.
`gpu-setup --check` prints `not checked:` when the docker group is still pending and sudo
would prompt; open a new session.

**External GPU (eGPU) runbook.** Attach it before WSL starts: WSL reads the devices once
when its VM boots. Do not unplug it under load: hot-unplug while a container or the Windows
driver is using the GPU can hang or crash the WSL VM. To detach cleanly, stop GPU
containers, `wsl --shutdown`, then unplug. A GPU attached while WSL runs is `stale` when
Windows has picked it up; the recovery line is the fix. Some enclosures are not picked up
again by Windows after a hot re-attach (seen with the Razer Core X V2, 2026-11-30): Windows
itself has no NVIDIA device, gpu-check reports `absent`, and `wsl --shutdown` does not help.
Restart Windows with the eGPU attached.

Acceptance (on the machine):

1. `./bootstrap apply --add-profiles gpu-nvidia` succeeds; verify is green.
2. eGPU attached: `script/gpu-check --vendors nvidia --container` prints `gpu nvidia: present` and passes.
3. `docker run --rm --gpus all ollama/ollama` (or any CUDA image) sees the 4090.
4. eGPU detached, WSL restarted: `script/gpu-check --vendors nvidia` prints
   `gpu nvidia: absent` and `other GPUs (not used by containers): Intel(R) Graphics`;
   verify is green with the note; a fresh `./bootstrap apply` succeeds. This is also the
   acceptance for "a machine without an NVIDIA GPU".
5. eGPU attached while WSL is running (or a stale VM): `gpu nvidia: stale` with the
   recovery; after `wsl --shutdown`, `present`.
   If Windows does not pick the eGPU up again (the case above), this reads `absent`;
   restart Windows with it attached, then `present`.

A built-in NVIDIA GPU, several NVIDIA GPUs, AMD-only machines and `--target linux` with an
NVIDIA card are covered by fixtures only (`tests/gpu-check.sh`).

**Adding a GPU vendor later (for example `gpu-amd`).** Three pieces and no change to the
NVIDIA path: `script/lib/gpu-<vendor>.sh` with `gpu_vendor_state_<vendor>` and
`gpu_vendor_container_<vendor>` (the completeness test in `tests/gpu-check.sh` requires
both); a profile (`profiles/gpu-<vendor>.Brewfile` and every place the catalogue is
declared); and a case arm in `gpu_vendors_for_profiles` in `script/lib/gpu.sh`. The vendor
module name must match `^[a-z0-9]+$` and the PCI vendor-id name in `gpu_vendor_name`.

Check the vendor sources without changing anything:

```bash
./script/apt-vendor --profiles core,runtime-docker --target linux --check
./script/docker-setup --profiles core,runtime-docker --check
```

Both exit 1 and print each drift (missing or changed keyring or source, a missing
package, an installed conflict, dockerd not enabled or active, you not in the group).
`./script/verify` runs them for the recorded profiles. The keyrings are
`/etc/apt/keyrings/<key>.asc` and the sources `/etc/apt/sources.list.d/<id>.sources`.

If `apt-vendor` stops with "Conflicting APT sources found", another file already
configures that URI with a different `Signed-By` (typically a vendor's own `.list` or
`.sources`). Nothing was written. Remove or rename the file it names, then re-run; the
script never deletes files it did not write. To update a vendor package use
`sudo apt-get update && sudo apt-get upgrade`; the repositories are unpinned (ADR-011).

### The container substrate

`./bootstrap apply` builds it after chezmoi: network `k3d-lan` (172.30.0.0/16), registry
`shared-registry` (container `k3d-shared-registry`) on `127.0.0.1:5000` (only with the
`kubernetes` profile) and the buildx builder `dev`. All stateless; nothing with data
belongs here. Inspect or re-check it at any time:

```bash
./script/docker-substrate --profiles core,kubernetes,runtime-docker --status
./script/docker-substrate --profiles core,kubernetes,runtime-docker --verify
```

`--dry-run` prints what apply would run. The script never deletes anything: on drift (a
network on another subnet, a registry off loopback) it exits 1 and prints the command
that fixes it; apply refuses a subnet that overlaps a route the machine already has.
Names and ports can be overridden with `SUBSTRATE_NETWORK`, `SUBSTRATE_NETWORK_SUBNET`,
`SUBSTRATE_REGISTRY`, `SUBSTRATE_REGISTRY_HOST`, `SUBSTRATE_REGISTRY_PORT` and
`SUBSTRATE_BUILDER`.

A variable lasts one run; bootstrap and verify call the script without it and would
then report drift. To keep an override, record it in
`${XDG_CONFIG_HOME:-~/.config}/setup-dev-linux-wsl/substrate.env`. When apply refuses
the default subnet because a route overlaps it, it prints the two commands:

```bash
mkdir -p ~/.config/setup-dev-linux-wsl && printf 'SUBSTRATE_NETWORK_SUBNET=%s\n' '<cidr>' >> ~/.config/setup-dev-linux-wsl/substrate.env
./script/docker-substrate --profiles <CSV>
```

The file is parsed, never sourced: one `NAME=value` per line, blank lines and `#`
comments allowed, `NAME` one of the six `SUBSTRATE_*` names and the value only letters,
digits and `. _ : / -`; a later line wins. It must be a regular file you own, not
group- or world-writable (`chmod go-w` it if your umask made it so). Anything else
stops the script, in every mode, naming the line. A variable set in the environment
still wins over the file, and the file wins over the defaults; a subnet from the file
is checked like one from the environment.

Before the docker group is active the script runs Docker as you through
`sudo -u <you> -g docker`. `./script/verify` never prompts: when sudo runs without a
password it really checks Docker and the substrate through
`sudo -n -u <you> -g docker`; when sudo would ask for one, "Docker usable" and
"container substrate" pass with `not checked: needs sudo (run verify from a new
session)` indented under their `[OK]` line. Any `not checked:` or `note:` line of a
passing check is shown that way, such as docker-setup's
`note: iptables not checked: sudo needs a password (run 'sudo -v' first)`; the rest
of a pass's output is hidden. The script's read-only modes (`--verify`, `--check`,
`--status`, `--dry-run`) use `sudo -n` too, so `./bootstrap plan` never prompts.

Clusters are project-owned. Keep a `k3d.yaml` in the project repository and point it at
the substrate, binding cluster ports to loopback (`127.0.0.1:8080:80`):

```yaml
network: k3d-lan
registries:
  use:
    - k3d-shared-registry:5000
```

As on the Mac, pin the k3s image to the production minor version and set non-default
`--cluster-cidr` and `--service-cidr` before creation (CIDRs cannot change on a running
cluster); check for VPN collisions with `ip -4 route` first.

Existing machines: run `./bootstrap apply --add-profiles runtime-docker` once (on the
`dev` distro). Until then every `./bootstrap plan` and `apply` logs one line saying the
recorded profiles do not include runtime-docker. To see whether the profile is already
recorded: `chezmoi data | grep -A8 profiles`.

### The Kubernetes inner loop: Tilt (ADR-029)

The project owns its `Tiltfile` and its cluster definition; this repository installs only
the binary.

```bash
kubectl config use-context k3d-<project>   # Tilt deploys to the CURRENT context
tilt up                                    # watch, rebuild, redeploy
tilt down                                  # remove what tilt up applied
```

The UI is at `http://localhost:10350`. On `--target wsl`, open that URL in the Windows
browser: WSL's localhost forwarding carries it. Keep it on loopback: do not pass
`--host 0.0.0.0` or set `TILT_HOST`, because the UI triggers rebuilds and shows logs that
can contain secrets. Tilt refuses a context it does not recognise as a dev cluster unless
the Tiltfile calls `allow_k8s_contexts()`; never add a shared or remote context there. A
Tiltfile runs shell commands, so read a cloned project's Tiltfile before `tilt up`, and pin
`ext://` extensions with `v1alpha1.extension_repo(name='default', url=..., ref=<tag>)`.

### L3 acceptance (by hand)

On a fresh `dev` distro, before the first `./bootstrap apply`:
`ip -4 route | grep '^172\.30\.'` prints nothing. If it prints a route, record another
subnet first (see "The container substrate" above).

After `./bootstrap apply`:

1. `docker run --rm hello-world` works from a new terminal (the handoff).
2. `docker compose up` of a two-service example starts and the services talk.
3. Windows reaches a published port at `localhost:<port>`.
4. A k3d cluster created from a `k3d.yaml` using `k3d-lan` and `shared-registry` comes up.
5. `./script/verify` is all green.
6. `single container runtime` catches a `wslc` container: `/mnt/c/Program Files/WSL/wslc.exe run -d <image>`
   makes verify fail; remove the container and it passes again.
7. `~/.docker/buildx/instances/dev` exists and is owned by you, not root
   (`stat -c %U ~/.docker/buildx/instances/dev`): the first run built it through
   `sudo -u <you> -g docker`, never as root.

### After the first apply: two steps you run yourself

The repository never changes your login shell and never uploads a key (ADR-007, ADR-005), so
these stay with you. Do both once per machine.

1. **Make your chosen shell the login shell.** Ubuntu's default login shell is bash,
   and the repository configures only the shell you chose (zsh by default). Until you
   switch, every new terminal, including `wsl -d dev`, opens in bash without Homebrew
   on `PATH`, so `chezmoi`, `mise` and the other tools report "command not found". Do
   not install the snap Ubuntu suggests; start `zsh` for the current session instead.
   Until you do, `apply` and `script/verify` end with an `[ACTION]` line naming the
   exact command; for zsh it is:

   ```bash
   chsh -s /usr/bin/zsh
   ```

   It asks for your Linux password. Then log out of the desktop session and back in:
   GNOME sets `$SHELL` at login, and Ghostty and other terminals start that shell, so a
   new terminal opened before you log out still runs bash. Check with `echo $SHELL`.
   For fish, `apply` also prints the line that adds its Homebrew path to
   `/etc/shells`, which `chsh` requires.
2. **Enrol this machine's SSH key** at GitHub, twice (see "Enrol this machine's SSH
   key" below).

## New machine (WSL, run by setup-dev-win)

The Windows repository runs this one inside the distro, so there is no terminal to
answer chezmoi's prompts:

```bash
./bootstrap apply --target wsl --non-interactive \
  --git-name "Your Name" --git-email you@example.com
```

`--non-interactive` requires both identity flags and uses chezmoi's defaults for the
rest. Values must not contain `,`, `=` or `"` (chezmoi's prompt flags cannot carry
them); bootstrap refuses them. A name that needs one of them can be entered at the
interactive prompt instead, or edited into `[data] gitName` afterwards: re-runs never
pass the recorded name back through those flags. Keep checkouts in the Linux filesystem: `script/verify`
fails if it finds git repositories under `/mnt`. The one exception is the Windows host
repository (origin ending in `/setup-dev-win`), which has to live on Windows (ADR-012).

The two steps in "After the first apply" apply here too: run `wsl -d dev`, then
`chsh -s /usr/bin/zsh`, and enrol the SSH key.

## Prove a first install in a throwaway machine (test-install)

`script/test-install` bootstraps from nothing, bootstraps again, verifies from a new
login shell and smoke-tests Docker (ADR-021). It changes the machine it runs on, so it
refuses unless `/etc/setup-dev-test-machine` exists (setup-dev-win's `script/test-vm.ps1` (W6, setup-dev-win PR #12)
creates the Hyper-V VM that has it and runs this) or
`SETUP_DEV_TEST_MACHINE=1` is set. It refuses as root, needs passwordless sudo, and needs
`$HOME` to be your passwd home (`sudo -i` uses that one). Before bootstrap it stops
`apt-daily.timer`, `apt-daily-upgrade.timer` and `unattended-upgrades.service` in the test
machine (a unit that will not stop is a `note:`), then waits for the apt locks.
`SUBSTRATE_NETWORK`, `SUBSTRATE_REGISTRY` and `SUBSTRATE_REGISTRY_PORT`, if you set them,
reach the smoke step as arguments.

In another throwaway Linux (never your own machine), as a normal user:

```bash
SETUP_DEV_TEST_MACHINE=1 ./script/test-install [--profiles core,runtime-docker,kubernetes]
```

Steps print `==> bootstrap`, `==> second apply (idempotence)`, `==> verify (new login
shell)` and the smoke headers. Reading the result: the last line is
`setup-dev-test-install: PASS` (exit 0) or `setup-dev-test-install: FAIL (<step>)` with
`<step>` one of `bootstrap`, `second apply`, `verify`, `smoke` (exit non-zero: 1 for a step
failure); the lines above it
say why. `FAIL (internal)` means an unexpected error (it keeps the original non-zero status); read the output above it. A line
beginning `not checked:` is a half that could not run (smoke needs `runtime-docker`; the
k3d cluster needs `kubernetes`); it is not a pass for that half. If the Default Switch
subnet overlaps the substrate default, `note: substrate subnet overridden to <cidr>
(Default Switch uses <its subnet> this boot)` appears; that override lasts for the run
only and is not written to `substrate.env`. The smoke step pulls `nginx:stable` and k3s
images anonymously from Docker Hub (rate limit, ADR-021), and k3d's own images from ghcr.io.

## What is stale (update-report)

```bash
./script/update-report [--target wsl|linux]
./script/update-report > report.txt    # warnings stay in the file
```

Read-only (ADR-022): it never uses sudo and never installs, upgrades, bumps or deletes
anything. It needs the network and the recorded selection (`./bootstrap apply` writes it;
without it the script says so). It exits 0 even with stale pins; read the text. Sections:

- `== Declared but not installed ==`: the rendered Brewfile (`brew bundle check
  --no-upgrade`), `script/apt-base --check`, `script/apt-vendor --check`. A
  `[WARN] ... not satisfied` lists what is missing; run `./bootstrap apply`.
- `== Waiting to upgrade ==`: declared Homebrew formulae, declared apt packages and mise
  runtimes with a newer version (mise is asked from your home directory, so a project's
  `mise.toml` is not read, and given 120 seconds; a row whose current version equals its
  latest, such as `rust stable stable stable`, changes nothing and is not listed). Only
  declared names are matched: a
  newer dependency of a declared package, such as a metapackage's, is not listed.
  Upgrade deliberately: `./bootstrap apply` brings Homebrew formulae and the apt base list
  current; vendor apt packages need
  `sudo apt-get update && sudo apt-get install --only-upgrade <name>`; mise runtimes need
  `mise upgrade`. The apt list is as fresh as your last `apt update`; the report refreshes
  nothing, and with no apt package lists at all it says `not checked`. The section ends
  `[OK] Nothing declared is waiting to upgrade.` only when every source answered;
  otherwise `Nothing waiting among the sources checked; N not checked (above).`
- `== Pinned tools ==`: `homebrew/brew.lock` against Homebrew's latest release. Stale: bump
  `tag` AND `commit` together (the commit the tag resolves to:
  `git ls-remote https://github.com/Homebrew/brew refs/tags/<tag>`); a fresh clone proves
  it (CI integration, `script/test-install`). This machine is already current through
  `brew update`.
- `== MCP catalogue ==`: each npm and PyPI pin in `mcp/catalogue.json` against its
  registry (a URL entry has no pin: it prints `not checked: <name> (remote URL, no
  version pin)` and makes no request), then the divergence from setup-dev-mac's `mcp/catalogue.json` (whole entries, name, `source`
  and command or URL, compared as exact JSON; order does not matter). A pin
  npm has deprecated or PyPI has yanked is stale whatever its number says
  (`<package> <pin> is deprecated on npm: <message>; latest is <latest>`, or
  `is yanked on PyPI`): a package that changes version scheme can pin a number higher
  than its new latest. Stale
  pin: bump it in `mcp/catalogue.json` and keep the Mac's catalogue in step. Divergence
  prints `only here:` and `only on the Mac:` entries; reconcile one copy with the
  other (each repository keeps its own).
- `== CI toolchain ==`: tool versions installed by `.github/workflows/` and actions pinned
  by SHA, against their latest GitHub releases. Bump the `@version`, `CHEZMOI_VERSION` AND
  `CHEZMOI_SHA256` together, or the action's SHA together with its `# vX` comment.

`not checked: <what> (<why>)` means that source could not be read (and is not a pass):
`network unreachable` (one connection failure stops the remaining network checks),
`response was not JSON`, `HTTP <code>`, `GitHub API rate limit; set GITHUB_TOKEN`,
`no registry for <launcher>` (a catalogue launcher other than npx or uvx) or `none parsed`
(the catalogue or the workflows yielded no pins). Set
`GITHUB_TOKEN` to lift GitHub's 60 requests an hour; it is sent to api.github.com only, on
curl's stdin, never on a command line. A prerelease "latest" is never offered. There is no
cleanup section: this repository never removes packages. `MCP_CATALOGUE`, `BREW_LOCK`,
`WORKFLOW_DIR` and `APT_LISTS_DIR` exist for the tests only.

## Agent policy (Claude Code and Codex)

`./bootstrap apply` runs `script/agent-policy` (step "agent policy", after "Homebrew
packages") and `./script/verify` checks it. What is installed where:

| Profile selected | File | Agent |
| --- | --- | --- |
| `ai-agents` | `/etc/claude-code/managed-settings.json` | Claude Code |
| `dev` | `/etc/codex/requirements.toml` | Codex |

Both are rendered from `mcp/catalogue.json` (ADR-019), mode `0644 root:root`. Each is
staged as `<file>.new` and checked as root (its hash, owner, mode, not a symlink) before it
is moved into place, and apply refuses a policy directory another user can write to. A changed
existing file is first copied to `<file>.backup.<UTC timestamp>` (root's, `0644`), with a
warning; nothing is deleted. Each file is owned whole by the script: any other key in it survives only in
the backup. Extra Claude Code settings belong in `/etc/claude-code/managed-settings.d/`.
`./script/agent-policy --profiles CSV --check` reports drift (with up to 20 lines of
`diff -u` for a differing file, and a file that is a symlink, not root's or not `0644`) and
exits 1 without sudo. `./script/verify` runs it with the test-only `AGENT_POLICY_*`
overrides unset, all but `AGENT_POLICY_LOCAL`. It needs python3 3.11+,
installed by `apt/base.list`; on a bare machine `--check` says it cannot check yet.

**Effect on existing servers.** After the first apply, every Claude Code MCP server
outside the catalogue is refused, including plugin-supplied servers (often unpinned
`npx -y ...`) and every HTTP/SSE server outside the catalogue. In
Codex a server is disabled unless its config table name equals the catalogue name
(`context7`, `fetch`, `git`, `sequential-thinking`, `atlassian`, `slack`) and its
executable and args match exactly, or its URL matches exactly. To see what was blocked: `claude mcp list` (blocked
servers disappear) and Codex's disabled-server report. The apply step logs one line per
agent when it installs or replaces a file, and none on a no-change run.

On WSL the files are a fallback. The real control is setup-dev-win's
`C:\Program Files\ClaudeCode\managed-settings.json` with `wslInheritsWindowsSettings:
true` (Claude Code 2.1.118 or later per its changelog; Anthropic's settings reference
records no version). `./script/verify --target wsl` prints an INFO line about it. The
detection parses `/mnt/c/Program Files/ClaudeCode/managed-settings.json` with
python3 and reads the top-level key only: it reports, it never enforces, and it is never a failure. When a Windows admin document is
present, Claude Code ignores `/etc/claude-code`.

### The mcp command (ADR-025)

```bash
./script/mcp list                 # NAME SOURCE ORIGIN ENTRY REGISTERED (Claude Code/Codex)
./script/mcp install NAME...|--all   # register user-source servers
./script/mcp versions             # each pin against the latest release; changes nothing
./script/mcp repin NAME...|--all [--dry-run]
./script/mcp policy apply | diff | verify | suspend | resume
```

`install` registers `user` servers in Claude Code (when `ai-agents` is selected) and Codex
(when `dev` is), and refuses a server unless each targeted agent's installed policy already
contains it: run `policy apply` first. A `plugin`, `connector` or `project` server is brought
by something else and there is nothing to install. For a server in the catalogue the exact
command is in `mcp/catalogue.json`, for example
`claude mcp add context7 -- npx -y @upstash/context7-mcp@4.9.1`. Codex matches the executable
exactly, so a Codex entry says `command = "npx"`, not a full path.

### Servers only this machine needs

Put them in `~/.config/setup-dev-linux-wsl/mcp-local.json` (override `AGENT_POLICY_LOCAL`),
never in the repository. It is a JSON array in the catalogue's shape; `source` may be omitted.

```json
[
  { "name": "my-bridge", "command": ["/path/to/server", "--stdio"] },
  { "name": "my-local-http", "url": "http://127.0.0.1:5055/mcp" }
]
```

Rules: the catalogue's, plus `http` only for `127.0.0.1`, `localhost` or `[::1]` with an
explicit port, and a name must not equal a catalogue name. The file must be owned by you and
not writable by group or others. `policy apply` shows the entries it will allow, for Claude
Code and for Codex, each with a diff against what is installed, before the sudo prompt, then installs
`/etc/claude-code/managed-settings.d/50-local.json` and appends the tables to Codex's
`requirements.toml`. Remove the file (or empty it) and re-apply to stop allowing them. An
invalid file installs nothing and names the entry. `policy verify` also fails on any other
`managed-settings.d/*.json` or a directory that is not root-owned.

On WSL, Claude Code in `dev` follows the Windows policy and its drop-ins
(`wslInheritsWindowsSettings`), so `/etc/claude-code` is a fallback. A server used only in
WSL also goes in setup-dev-win's local file. Whether WSL's Claude Code reads the Windows
`managed-settings.d` is still to be confirmed (TASKS).

### Servers a project brings (ADR-028)

Claude Code's allowlist is a soft one, so a project allows its own server without `sudo`
and without `policy apply`. Define the server in the project's `.mcp.json`, then add a
matching entry under `allowedMcpServers` in the project's `.claude/settings.json`, or in
`.claude/settings.local.json` when the command holds a machine path:

```json
{
  "allowedMcpServers": [
    { "serverCommand": ["/path/to/server", "serve", "--workspace", "/path/to/project"] }
  ]
}
```

Use `serverCommand` (the exact command and every argument, in order) or `serverUrl`. A
`serverName` entry does nothing: the managed list has command and URL entries, so Claude
Code matches stdio servers by command only and remote servers by URL only. Nothing here
validates a project's entry, so pin a resolver spec yourself, and read the
`allowedMcpServers` block of a repository you did not write before starting a session in it.

This is Claude Code only. Codex's `requirements.toml` stays strict: a project server Codex
should load still goes in the machine-local file.

### Suspending the policy

`./script/mcp policy suspend` moves Claude Code's managed file and drop-in into
`/etc/claude-code/suspended/`; any server then loads. Codex stays enforced. `policy resume`
(or any `policy apply`) installs the declared render and the local file as it stands and
removes `suspended/`. While suspended, `policy verify` and `./script/verify` fail with
`Claude Code MCP policy SUSPENDED since ...`. Nothing resumes it automatically.

### Adding a catalogue server

Add the entry (with its `source`) to `mcp/catalogue.json` here and in setup-dev-mac and
setup-dev-win, update both golden files in `tests/fixtures/agent-policy/`, run
`./script/test`, then `./script/mcp policy apply`.

### Moving Atlassian off mcp-remote (ADR-023)

`atlassian` is now the URL `https://mcp.atlassian.com/v2/mcp`; the old
`npx -y mcp-remote@0.17.2 ...` servers no longer match the policy. Remove them first,
then add the URL and sign in:

```bash
claude mcp remove atlassian
claude mcp add --transport http -s user atlassian https://mcp.atlassian.com/v2/mcp
claude mcp login atlassian

codex mcp remove atlassian
codex mcp add atlassian --url https://mcp.atlassian.com/v2/mcp
codex mcp login atlassian
```

When both logins work, delete `~/.mcp-auth`, where mcp-remote kept its tokens, if nothing else
on this machine uses mcp-remote (other clients, such as Claude Desktop or Cursor, may keep
their sign-ins there). Deleting the files does not revoke the old grant at Atlassian: revoke
the old mcp-remote authorization under Connected apps in your Atlassian account settings.

### Bumping a pin (three repositories)

`./script/mcp versions` shows what is behind (and setup-dev-mac's `update-report` flags it).
`./script/mcp repin NAME` rewrites the pin in `mcp/catalogue.json` and in both golden files,
runs `tests/agent-policy.sh` and `tests/update-report.sh`, restores everything if either
fails, never commits, and prints the same change for setup-dev-mac and setup-dev-win.
setup-dev-win's `mcp\catalogue.json`, and so "identical across the three repositories"
(AGENTS.md), hold once its `mcp-command` branch merges. Then
`./script/mcp policy apply` and `./script/verify`. Until the Mac repins too, `update-report`
reports the difference.

### Acceptance (by hand)

1. `./script/verify` shows `[OK] agent policy`.
2. `claude` then `/status` shows the managed source. `claude mcp add` of an unlisted server
   fails with "not allowed by enterprise policy"; a catalogue server with its exact command
   works.
3. An unlisted server in `~/.codex/config.toml` is reported disabled by Codex.
4. The ADR-025 checks: see TASKS.

## Backup

The `backup` profile (default) installs `restic` and `rclone`. Nothing is configured or
scheduled: this section is the whole workflow (ADR-026). Code lives in git, so back up only
the `$HOME` state that is nowhere else. On WSL, the Windows side backs up the Windows profile
and `D:`, and an occasional `wsl --export` of the distro is the disaster image (setup-dev-win's
runbook).

Store the repository password in the password manager before creating the repository. Losing
it makes every backup unrecoverable. Backend credentials stay in rclone's own config, never in
this repository.

```bash
rclone config                                    # configure the off-site backend
export RESTIC_REPOSITORY="rclone:remote:$(hostname)-home"
restic init
```

Back up, then verify. Paths that do not exist on this machine are skipped with a warning:

```bash
restic backup \
  ~/.gnupg \
  ~/.config/sops/age \
  ~/.local/share/atuin ~/.config/atuin \
  ~/.kube \
  --exclude-caches --exclude "$HOME/.kube/cache"
restic check --read-data-subset=5%
```

Add any other state you keep outside git, such as notes or project `.env` files. Run a
restore drill into a scratch directory before relying on the repository, and repeat it
periodically. An untested backup is not a backup.

```bash
restic restore latest --target /tmp/restore-drill
```

Schedule it (a systemd user timer or cron) only after the manual workflow is proven, and keep
it under your own control rather than adding it to this repository.

## Re-running safely

`./bootstrap apply` is safe to re-run and converges on the same state, but it is not
a no-op, and it never uninstalls anything. Every apply runs `sudo apt-get update` and
installs the base list, which also upgrades a listed package that has a newer
candidate; runs `brew update`, which moves Homebrew itself forward (see ADR-004); and
runs `brew bundle install`, which installs missing formulae and, by default, upgrades
outdated ones. mise installs only runtimes that are missing. Before chezmoi writes, every existing file it would
change is copied to `<file>.backup.<UTC timestamp>`; brand-new files need no backup.
If `~/.config/chezmoi/chezmoi.toml` points at a different source directory it is
backed up too, before `chezmoi init` rewrites it.

Once `~/.config/chezmoi/chezmoi.toml` exists, its `[data]` section is the record of
how this machine was set up, and chezmoi keeps those values whatever flags you pass.
So bootstrap treats it as the source of truth:

- Options you leave out (`--profiles`, `--shell`, `--git-name`, `--git-email`) default
  to the recorded values, and a plain `./bootstrap apply` re-run reproduces the same
  machine.
- An option that disagrees with the record fails before anything runs, naming the
  file and the `[data]` key (`profiles`, `shell`, `gitName`, `gitEmail`). To change
  one, edit that key in the file, then re-run with the new value.

`./bootstrap plan` and `./script/verify` change nothing: they run only the `--check`
forms (the package check renders its Brewfile to a temporary file) and, once chezmoi
is initialised, `chezmoi diff`. `./script/verify` reads profiles and shell from the
same record, so it checks what this machine was set up with, and it fails with a
clear message if chezmoi is not initialised. It reports each check and exits 1 if
any failed. Its chezmoi check ignores scripts, because the SSH hooks run on every
apply by design. The login-shell line is informational.

If `mise install` fails during apply (a network error, an unavailable version), the
runtimes hook exits non-zero, so the apply fails and chezmoi retries the hook on the
next apply; the hooks after it wait for that run. `./script/verify` reports missing
runtimes and names `mise install` as the remedy.

Install, update and recovery procedures beyond this are added as they are built.

## Enrol this machine's SSH key

Every machine has its own SSH key, `~/.ssh/id_ed25519`. `chezmoi apply` generates it
the first time (hook `run_after_12_ssh-key`) and never overwrites, replaces or
copies it. The same key authenticates you to GitHub and signs your commits, and GitHub
treats those as two separate enrolments, so the public key is added **twice**.

1. Print the public key: `cat ~/.ssh/id_ed25519.pub`.
2. Open <https://github.com/settings/ssh/new>, choose **Authentication Key**, paste it
   and save.
3. Open the same page again, choose **Signing Key**, paste the same key and save.
4. Confirm the host key once, by hand: `ssh -T git@github.com`. Compare the fingerprint
   with the list GitHub publishes before answering `yes`. The repository never adds
   GitHub's host keys for you.
5. Switch existing checkouts from https to ssh:
   `git remote set-url origin git@github.com:<owner>/<repo>.git`
6. Check the result: `./script/identity --check`. It verifies the key and its mode, then
   checks commit signing according to `[data] gitSigningMethod` in the chezmoi config:
   for `ssh` it proves signing by creating and verifying a commit in a throwaway
   repository; for `gpg` it asserts `gpg.format = openpgp` and says that gpg signing
   itself is not exercised; for `none` the SSH key is all it requires. If GitHub
   cannot be reached or the key is not yet enrolled it prints a reminder and carries
   on; that step is informational.

Commit signing uses `gpg.format = ssh` with `~/.config/git/allowed_signers`, which the
hook `run_after_13_allowed-signers` writes locally from your public key. It is
not tracked. Both hooks run on every apply, so after replacing or deleting the key,
`chezmoi apply` regenerates the key if missing and rewrites the file when its content differs.

The key has no passphrase, so at rest it is protected only by disk encryption. Add one
with `ssh-keygen -p -f ~/.ssh/id_ed25519`. Neither WSL nor a headless login starts an
ssh-agent by default, so without one you are asked for the passphrase on every use,
including every signed commit. Start one in the shell (`eval "$(ssh-agent -s)"`) and
`AddKeysToAgent yes` adds the key on first use, so you are asked once per agent.

`script/identity` (and so `script/verify`) never asks for the passphrase. When the key has
one and no ssh-agent holds it, the commit-signing and GitHub steps print `not checked:`
instead of running and the identity check still passes; run `ssh-add` (it asks once),
then verify again to exercise them. Under setup-dev-win's `verify.ps1` (a new login shell
with no `SSH_AUTH_SOCK`, since this repository starts no agent on a fixed socket) the two
steps stay `not checked` unless an agent is reachable from a new login shell; exercise them
by running `./script/verify` in the same distro shell right after `ssh-add`.

Per-host SSH settings go in `~/.ssh/config.d/`, which the managed config includes first.
Nothing in there is managed or tracked.

### Revoke a lost machine

Because the private key never left that machine, revocation is a single action at the
forge: open <https://github.com/settings/keys>, delete the entries for that machine (its
key appears in both the Authentication and the Signing lists, identified by the
`user@hostname` comment) and, if it held access elsewhere, remove its public key from
those servers' `authorized_keys`. No other machine is affected and nothing needs rotating.
Commits already signed by the revoked key remain in history; verify old ones locally
with `git verify-commit` against an allowed_signers file that still lists the old key.

## LM Studio from WSL: llm-relay

1. On Windows, open LM Studio, load a model and switch the server on (Developer tab:
   status **Running**, `Reachable at: http://127.0.0.1:1234`). Keep "Serve on Local
   Network" off.
2. In a WSL terminal tab: `llm-relay` (or `llm-relay <port>` for another port). It checks
   that LM Studio answers, then relays until you press Ctrl+C.
3. Point tools at `http://127.0.0.1:1234/v1` inside WSL.

Containers cannot use `127.0.0.1`, which is their own. `llm-relay` also listens on the
IPv4 gateway of the Docker network `bridge` and of `k3d-lan` (or `$SUBSTRATE_NETWORK`),
and prints one `Relaying <address>:1234 (WSL) to localhost:1234 (Windows).` line per
address. A gateway that is not a private IPv4 address is skipped with a warning. If docker
is unusable or a network is missing, only loopback is bound. `llm-relay` reads
`SUBSTRATE_NETWORK` from the environment only, not from `substrate.env`; if the substrate
network was renamed there, export it before starting `llm-relay`.

- Docker: `docker run --add-host=host.docker.internal:host-gateway ...`, then
  `http://host.docker.internal:1234/v1`.
- k3d cluster on `k3d-lan`: `http://host.k3d.internal:1234/v1`. k3d adds that name to the
  cluster's CoreDNS host list at creation, and CoreDNS picks it up on its next reload: for up
  to about a minute after `k3d cluster create`, pods get `Could not resolve host:
  host.k3d.internal`. Wait and retry; the gateway address (`http://172.30.0.1:1234/v1`)
  works at once. `kubectl -n kube-system get configmap coredns -o jsonpath='{.data.NodeHosts}'`
  shows the entry.

Acceptance, with LM Studio serving and `llm-relay` running:

    docker run --rm --add-host=host.docker.internal:host-gateway curlimages/curl:8.11.1 -s http://host.docker.internal:1234/v1/models

and, from a pod in a k3d cluster on `k3d-lan`:

    curl -s http://host.k3d.internal:1234/v1/models

Each prints LM Studio's model list. Ctrl+C stops every listener; connections already open
finish on their own.

`llm-relay --check` sends one request and prints LM Studio's answer, or "Nothing listens on
Windows localhost:1234" when the server is off. Errors from the Windows side are in
`~/.local/state/llm-relay.log`. "port 1234 is already in use" means another `llm-relay`
is running. See ADR-013 and ADR-024.

## Quick SSH: conn

`conn` (`~/.local/bin`, the same script as on the Mac) is an fzf picker over the `Host`
aliases in `~/.ssh/config.d/`: `conn` lists them, `conn web` connects straight away when
one alias matches, `conn sftp` or `conn scp` switch mode, and `conn -n` prints the command
instead of running it. `~/.ssh/config.d/` is deliberately not managed by this repository,
so private hostnames never reach it: copy your host files there from the Mac (for example
`scp mac:~/.ssh/config.d/* ~/.ssh/config.d/`). This machine has its own SSH key (see
"Enrol this machine's SSH key"), so add its public key to each server's
`~/.ssh/authorized_keys` before the first `conn`.

## Proxy: proxyon and proxyoff

`proxyon` sets `http_proxy`, `https_proxy`, `all_proxy` and `no_proxy` (and the upper-case
forms) for the current shell; `proxyoff` restores what was there before. The values live
in a private file this repository never manages, `~/.config/proxy/proxy.local.json` (or
the path in `PROXY_SETTINGS`), with exactly these four string keys:

```json
{"http_proxy": "http://proxy.example:3128", "https_proxy": "http://proxy.example:3128",
 "all_proxy": "", "no_proxy": "localhost,127.0.0.1"}
```

`mkdir -p ~/.config/proxy && chmod 700 ~/.config/proxy`, write the file, then
`chmod 600 ~/.config/proxy/proxy.local.json`. An empty string clears that variable. A file
from setup-dev-linux (`~/.config/linux-os-setup/proxy.local.json`) has the same format and
can be moved here. `proxy-settings` explains any rejection (wrong mode, symlink, unknown
key, bad URL). See ADR-014.

## Git shortcuts

The everyday oh-my-zsh git aliases are back under the same names: `g`, `ga`, `gaa`, `gb`,
`gc`, `gcmsg`, `gco`, `gcb`, `gsw`, `gd`, `gds`, `gf`, `gl`, `gp`, `gpf`, `glog`, `grb`,
`grbi`, `gst`, `gsta`, `gstp`. In zsh they are aliases (`alias` lists them); in fish they
are abbreviations that expand as you type.
