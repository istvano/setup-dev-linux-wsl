# L4: GPU in WSL — design

Date: 2026-11-29. Narrows spec section 7.8 of `2026-11-24-setup-dev-win-linux-design.md`.
Milestone L4 in `TASKS.md`.

## Intent

The operator runs GPU workloads such as ollama **in containers** inside the `dev`
distro, on the RTX 4090 in a Razer Core X V2 eGPU attached to the Windows host. The
repository's job is the path from the container to the GPU and a check that says
whether that path works right now. The model server itself is a project service:
it lives in the project that runs it, never in this repository.

The operator does not need CUDA on the distro now, but wants it installable later
without a redesign: a separate opt-in profile, `gpu-cuda`.

## Facts from the machine (2026-11-29, eGPU attached)

- Windows `nvidia-smi.exe`: driver 621.24, CUDA UMD 13.5, `NVIDIA GeForce RTX 4090`,
  bus `00000000:89:00.0`, driver model WDDM.
- In `dev` (`VERSION_CODENAME=resolute`): `/usr/lib/wsl/lib/nvidia-smi` works and sees
  the same GPU on the same bus. It reports **620.73.02** as its version and KMD
  621.24: the Linux user-mode library version differs from the Windows driver
  version for the same driver. Version strings are never compared across the two.
- `/usr/lib/wsl/lib` carries `libcuda.so*` and `libnvidia-ml.so.1` from the Windows
  driver. `nvidia-smi.exe` resolves to `/mnt/c/WINDOWS/system32/nvidia-smi.exe`
  through the kept Windows PATH (ADR-018).
- No NVIDIA or CUDA package is installed; `/etc/apt/sources.list.d` has no NVIDIA
  source; Docker's runtimes are `runc` and `io.containerd.runc.v2` only.

## Goals

1. `docker run --gpus all <image> nvidia-smi` works in `dev` after `./bootstrap apply`
   with `gpu-nvidia` selected (and on `--target linux`, as today).
2. `script/gpu-check` reports exactly one state: `present`, `absent`, `stale` or
   `failed`, with the recovery for `stale`.
3. Provisioning succeeds with the eGPU absent.
4. `gpu-cuda` exists as an opt-in profile that installs the CUDA toolkit when the
   operator selects it; nothing selects it by default.

## Non-goals

- Any ML framework, model server or model download (projects own them; uv envs bring
  PyTorch's CUDA wheels, images bring their CUDA runtime).
- The Windows NVIDIA driver: manual install (spec 7.2). Reporting it in setup-dev-win's
  verify is a Windows-repository task, not this one.
- CDI-only or rootless GPU setups; Kubernetes GPU scheduling (k3d with GPUs).

## Anti-goals

- **A Linux display driver on WSL.** `cuda-drivers`, `nvidia-open`, `nvidia-driver-*`,
  and the bare `cuda` metapackage (which pulls `cuda-drivers`) must never be installed by
  this repository; installing one on WSL breaks the GPU that `/usr/lib/wsl/lib`
  provides. A test refutes those names in `apt/vendor.list`.
- A `verify` that fails because the eGPU is unplugged.
- A `gpu-check` that reports `stale` on a healthy machine because Windows and Linux
  print different version numbers.

## Approaches considered

- **A. GPU for containers only (chosen).** NVIDIA Container Toolkit on both targets,
  Docker configured for it, `gpu-check`. No CUDA toolkit. Everything ollama in a
  container needs.
- **B. Spec as written: A plus the CUDA toolkit.** Several GB and `nvcc` that no
  container workload uses, and a toolkit version tied to the Windows driver's CUDA
  version, which every driver update can break.
- **C. A now, CUDA later.** The operator chose A and asked for the CUDA toolkit to be a
  separate profile now, so it is built here as `gpu-cuda` (below) rather than left as
  a TASKS note.

## Design

### Profiles

- `gpu-nvidia` (existing, opt-in): the NVIDIA Container Toolkit. Now allowed on both
  targets: the `require_target_profiles` refusal in `bootstrap` is removed and the
  `nvidia-container-toolkit` row in `apt/vendor.list` changes its target from `linux`
  to `both`. It **requires `runtime-docker`**: bootstrap refuses `gpu-nvidia` without
  it, with the guards, before any change (fail closed; same place the refusal was).
- `gpu-cuda` (new, opt-in, both targets): the CUDA toolkit. Independent of
  `gpu-nvidia` and of Docker. Joins `VALID_PROFILES` and every other place the profile
  catalogue is declared (README, OPERATIONS, ARCHITECTURE, an empty
  `profiles/gpu-cuda.Brewfile` with the same comment form as `gpu-nvidia`'s, and the
  tests that enumerate vendor-apt profiles).

### `gpu-nvidia`: Docker configuration

A new script, `script/gpu-setup --profiles CSV [--check]`, run by bootstrap as step
"GPU containers" right after "Docker Engine" (plan runs `--check`). With `gpu-nvidia`
not selected it logs "nothing to do" and exits 0.

- Apply: requires `nvidia-ctk` (installed by apt-vendor, which runs earlier); runs
  `sudo nvidia-ctk runtime configure --runtime=docker`; restarts Docker only when
  `/etc/docker/daemon.json` changed (compare before and after). `docker-setup` already
  keeps the `runtimes` key this adds (ADR-016 item 5).
- `--check`: never prompts and never runs anything as root; passes when `nvidia-ctk` is
  installed and `docker info` lists a runtime named `nvidia`; otherwise prints what is
  missing and the remedy (`./bootstrap apply`). `docker info` goes through
  `docker_group_run` with `DOCKER_GROUP_NONINTERACTIVE=1` (`sudo -n` as the operator,
  never root), and prints a `not checked:` note when that would prompt, exactly as
  `docker_usable` in `script/lib/common.sh` does. **Builder's call, marked:** on a first
  install the operator's docker group is only pending in the running session (ADR-018
  item 7), so a plain `docker info` would fail and end `./bootstrap apply` red. Reading
  `runtimes.nvidia` from `daemon.json` instead was rejected: it does not prove dockerd
  loaded it.
- Works with the eGPU absent: configuring the runtime needs no GPU.
- The builder confirms the configure command against NVIDIA's current Container
  Toolkit install guide (WSL section) and records the URL and date in ADR-020. If the
  guide prescribes CDI generation for WSL instead (`nvidia-ctk cdi generate`), follow it
  and say so in the ADR.

### `gpu-cuda`: the CUDA toolkit

- A new row in `apt/vendor.list`: id `cuda`, profile `gpu-cuda`, target `both`, URI
  `https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2604/x86_64`, flat
  suite `/`, comps `-`, package `cuda-toolkit` (the unversioned metapackage: newest
  stable per ADR-011; it does not depend on any driver).
- The key is committed under `apt/keys/` with its fingerprint asserted, like every
  vendor key (ADR-016); NVIDIA's `cuda-keyring` .deb is not used, because a package that
  installs its own key bypasses that assertion. The CUDA repository's key differs from
  the Container Toolkit's, so it gets its own keyring id (`nvidia-cuda`). The builder
  downloads it from NVIDIA, records the fingerprint and the URL in ADR-020.
- **Driver block:** with `gpu-cuda`, apt-vendor also installs
  `/etc/apt/preferences.d/nvidia-cuda-no-driver` (0644) giving `Pin-Priority: -1` to
  `cuda-drivers*`, `nvidia-driver-*`, `nvidia-open*` and `cuda` from the CUDA origin,
  so a later manual `apt install cuda` cannot pull a display driver from that repo. On
  `--target linux` the driver comes from Ubuntu's own archive (setup-dev-linux), which
  the pin does not touch.
- PATH: both shells prepend `/usr/local/cuda/bin` when that directory exists (guarded,
  no profile template needed). zsh and fish carry the identical rule.
- Version coupling: the toolkit may be newer than the Windows driver supports. Not a
  provisioning failure; `gpu-check` reports it (below).

### `script/gpu-check`

`script/gpu-check [--container]`. Runs with `gpu-nvidia` or `gpu-cuda` in the profile
list (verify decides; the script itself does not read profiles). Prints one state line,
`gpu: <state>`, then details.

GPUs are compared by **UUID** (`nvidia-smi --query-gpu=uuid,name,pci.bus_id
--format=csv,noheader`), never by driver version.

**Measured signals** (2026-11-29, from WSL, eGPU unplugged and then plugged in with
`wsl --shutdown` in between):

| | eGPU unplugged | eGPU plugged in |
|---|---|---|
| `nvidia-smi.exe -L` | exit 4, `NVIDIA-SMI has failed because you do not have sufficient permissions. Please try running as an administrator.` | exit 0, `GPU 0: NVIDIA GeForce RTX 4090 (UUID: GPU-…)` |
| `nvidia-smi -L` (Linux) | exit 255, `Failed to initialize NVML: N/A` | exit 0, the same line and the **same UUID** |
| `powershell.exe -NoProfile -Command "Get-PnpDevice -PresentOnly -Class Display …"` | only `PCI\VEN_8086…` (Intel) | adds `PCI\VEN_10DE&DEV_2684…`, `NVIDIA GeForce RTX 4090`, Status `OK` |

The Windows "no GPU" message is the same text a genuine permissions fault prints, so it
is **never** read as "no GPU". Windows GPU presence comes from PnP instead: a present
Display-class device whose InstanceId starts `PCI\VEN_10DE` (NVIDIA's PCI vendor id;
matched on the id, not the name). Run through interop with `-NoProfile`; about a second.

On `--target wsl`:

| NVIDIA device in PnP | `nvidia-smi.exe -L` | Linux `nvidia-smi -L` | State | Exit |
|---|---|---|---|---|
| none | any | exit 255 with `Failed to initialize NVML` | `absent` | 0 |
| present | lists UUIDs | the same UUIDs | `present` | 0 |
| present | lists UUIDs | exit 255 with `Failed to initialize NVML`, or a strict subset | `stale`: prints the recovery (stop containers, `wsl --shutdown` from Windows, reattach, reopen the distro) | 1 |
| present | fails | any | `failed` with its output (driver or permission fault) | 1 |
| none | any | lists GPUs | `failed` (inconsistent) | 1 |
| `powershell.exe` or `nvidia-smi.exe` not runnable (interop off, binary missing), or Linux fails any other way | | | `failed` with the error | 1 |

On `--target linux`: `present` (Linux `nvidia-smi -L` lists a GPU), `absent` (no
`nvidia-smi`, or `Failed to initialize NVML` / `No devices were found`), `failed` (any
other error). No `stale`, no PnP.

Fixtures for every row use invented UUIDs and InstanceIds: the machine's real GPU UUID
and PnP instance path are hardware identifiers and stay out of tracked files.

With `gpu-cuda`: when `/usr/local/cuda/version.json` exists and the GPU is present,
compare the toolkit's CUDA version with the driver's CUDA version (the `CUDA Version` /
`CUDA UMD Version` field of the Linux `nvidia-smi` header); a newer toolkit prints
`note: CUDA toolkit X.Y is newer than the driver supports (Z.W); update the Windows
NVIDIA driver`. A note, never a failure. With the GPU absent: `note: CUDA toolkit
version not compared (no GPU)`.

`--container` (present only): runs `docker run --rm --gpus all <image> nvidia-smi -L`
and fails unless it lists the same UUIDs. The Container Toolkit injects `nvidia-smi`
into the container, so the image is a plain `ubuntu:26.04`. The tag is used without a
digest, per ADR-011 (newest stable, nothing pinned) — **builder's call, marked**: this
repository has no digest-pinned images and the probe image runs nothing but the
injected `nvidia-smi`. Not run by verify (no image pulls in verify); used by the
OPERATIONS acceptance checks.

### verify

- With `gpu-nvidia`: `check "GPU containers (nvidia runtime)" script/gpu-setup --profiles
  "$profiles" --check` inside the existing `runtime-docker` block.
- With `gpu-nvidia` or `gpu-cuda`: `check "GPU" gpu_check_verify`, where `absent` passes
  with `note: eGPU absent; attach it before starting WSL` (so it shows under [OK]),
  `present` passes, `stale` and `failed` fail with gpu-check's output.

### Records

- ADR-020 "GPU in WSL: the Container Toolkit, gpu-check, CUDA as an opt-in profile":
  the facts above, approaches, decisions, the NVIDIA guide URLs and dates, the CUDA key
  fingerprint, the spec deviation (no CUDA toolkit in `gpu-nvidia`; `cuda-keyring` not
  used). ADR-016 and ADR-018 text that says `gpu-nvidia` is linux-only gets a pointer.
- OPERATIONS: the runbook (attach the eGPU before WSL starts; hot-unplug under load can
  hang or crash the WSL VM; recovery sequence); what each gpu-check state means; the
  acceptance checks below; how to add CUDA later (`./bootstrap apply --add-profiles
  gpu-cuda`).
- README and ARCHITECTURE: the profile table rows. TASKS: close L4.

## Acceptance (on the machine)

1. `./bootstrap apply --add-profiles gpu-nvidia` succeeds; verify is green.
2. eGPU attached: `script/gpu-check --container` prints `gpu: present` and passes.
3. `docker run --rm --gpus all ollama/ollama` (or any CUDA image) sees the 4090.
4. eGPU detached, WSL restarted: `script/gpu-check` prints `gpu: absent`; verify is green
   with the note; a fresh `./bootstrap apply` succeeds.
5. eGPU attached while WSL is running (or a stale VM): `gpu: stale` with the recovery;
   after `wsl --shutdown`, `present`.

## Left to the builder

- The exact NVIDIA install commands (from NVIDIA's current docs) and the CUDA key and its
  fingerprint.
- Test structure, following the repository's fakes (`tests/lib.sh`).
