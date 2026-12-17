# Decisions

Durable architectural decisions. Section references are to
`docs/superpowers/specs/2026-11-24-setup-dev-win-linux-design.md`.

## ADR-001: Two repositories, this one Linux-only

Status: accepted. Spec section 3.

The Windows and Linux halves live in separate repositories, so each follows its
platform's conventions. This repository covers Ubuntu only. It is unrelated to the
operator's existing `istvano/setup-dev-linux`, which is never modified or depended
on.

## ADR-002: Ubuntu 26.04 x86_64 only, with a release fallback rule

Status: accepted. Spec section 7.1.

Only Ubuntu 26.04 LTS on x86_64 is supported; there are no arm64 branches. Any other
distro or release fails closed before changes. If a vendor repo needed by a default,
`gpu-nvidia` or `gpu-cuda` profile has no 26.04 packages, the whole repo targets 24.04 LTS for v1.
Repos from different Ubuntu releases are never mixed.

Release check, 2026-11-24 (HTTP 200 for every URL; all four vendors support 26.04, so the
repo stays on 26.04):

- Docker: `https://download.docker.com/linux/ubuntu/dists/resolute/Release` (Suite
  `resolute`, amd64 listed) and `.../resolute/stable/binary-amd64/Packages` (`docker-ce`
  present).
- NVIDIA CUDA: `https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2604/x86_64/`
  and its `Release` (dated 2026-11-18) and `Packages`.
- NVIDIA Container Toolkit: `https://nvidia.github.io/libnvidia-container/stable/deb/amd64/Packages`
  and `.../stable/deb/nvidia-container-toolkit.list`. This repo is one release-agnostic
  flat repo (`deb ... $(ARCH) /`), so it has no 26.04 suite to be missing.
- Anthropic Claude Code: documented at https://code.claude.com/docs/en/setup as
  `deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main`
  (the keyring is installed here as `anthropic.asc`, one keyring per vendor; ADR-016).
  `https://downloads.claude.ai/claude-code/apt/stable/dists/stable/Release` and
  `.../main/binary-amd64/Packages` return 200. The suite is `stable`, not an Ubuntu
  codename, so it is distro-agnostic and has no 26.04 gap.

## ADR-003: apt base, vendor apt, Homebrew CLI, mise runtimes

Status: accepted. Spec section 3.

apt supplies the small base and vendor repos (Docker, NVIDIA, Anthropic, Microsoft,
Google). Homebrew on
Linux supplies CLI tools through composable profile Brewfiles, keeping the macOS
repo's profile model. mise manages language runtimes and uv manages Python.

## ADR-004: Homebrew by pinned git clone, no install script

Status: accepted. Spec section 7.3 and section 3.

Homebrew is installed by cloning `Homebrew/brew` at a pinned release tag and commit
into its prefix, which is Homebrew's documented alternative install. No
`curl ... | sh` appears anywhere, including CI. If the pinned clone proves
unsupported, the fallback is the official installer downloaded, reviewed against a
pinned hash, then run, documented as the single remote-script exception.

What the pin does and does not anchor: it verifies the FIRST clone only (HEAD must
equal the locked commit, or the clone is removed). `script/install-homebrew` then
runs `brew update` on every apply, which moves Homebrew forward to whatever upstream
publishes, and a later run accepts any HEAD that descends from the locked commit.
From then on Homebrew's own update channel is trusted, as it is on every Homebrew
installation; the pin is a reviewed starting point, not a freeze.

## ADR-005: SSH commit signing with per-machine keys

Status: accepted. Spec section 7.5.

Commits are signed with SSH using a per-machine `~/.ssh/id_ed25519` that is never
copied between machines. This deliberately differs from setup-dev-mac ADR-017. The
work identity is split with `includeIf gitdir:`, and `core.autocrlf` is false.

## ADR-006: Telemetry opt-outs carried from setup-dev-mac

Status: accepted. Spec section 8.4. Carried from setup-dev-mac ADR-046.

No tool reports usage to its vendor where a verified opt-out exists. Both shells
carry exactly `HOMEBREW_NO_ANALYTICS=1`, `AZURE_CORE_COLLECT_TELEMETRY=false`,
`CHECKPOINT_DISABLE=1`, `TILT_DISABLE_ANALYTICS=1` (added with Tilt by ADR-029) and
`DO_NOT_TRACK=1`, and a test compares them. A variable nothing reads is worse than none.

## ADR-007: Login shell reported, never changed

Status: accepted. Spec section 6.9.

zsh is the default interactive shell and fish the exclusive alternative. The
repository reports the account's login shell but never runs `chsh` or edits
`/etc/shells`; changing it is the operator's decision.

The report used to be easy to miss. The chezmoi hook that prints the `[ACTION]` line is
`run_onchange`, so it fires once, mid-way through the first apply, and the verify step
at the end said only `[INFO] Account login shell: /bin/bash (informational…)`. On the
first Ubuntu 26.04 host that left every new terminal in bash without Homebrew on PATH.
So `script/lib/common.sh` `login_shell_action` prints the `[ACTION]` and the exact
`chsh` command (plus the `/etc/shells` line for a Homebrew shell) whenever the login
shell is not the selected one: as the last line of `script/verify`, and, because
bootstrap passes `--defer-shell-action`, as the last line of every apply after
`bootstrap complete`. It is still printed, never run.

## ADR-008: One tool per job, default-profile cap of 70

Status: accepted. Carried from setup-dev-mac ADR-022.

Before adding a tool, check whether an installed one covers the use case. The
default profiles together may contain at most 70 entries, a cap enforced by a test
once profiles exist.

## ADR-009: codex via mise (aqua) on Linux

Status: accepted.

Context: `codex` was listed as a Homebrew formula in the dev profile. It is a cask
only, and the cask has no Linux build, so `brew bundle` failed on x86_64 Ubuntu. The
integration rehearsal on 2026-11-24 found it, which is what the formula-availability
check is for.

Decision: the dev profile no longer lists `codex` in `profiles/dev.Brewfile`. It is
declared in `chezmoi/dot_config/mise/config.toml.tmpl` as `"aqua:openai/codex"`, inside
the `dev` gate, at `"latest"` (ADR-011; it was an exact pin when this was written). No download-and-run script is involved.

Trust, stated as it is: the version string never fixed the content. The aqua registry
entry for `openai/codex` (`pkgs/openai/codex/registry.yaml`, checked 2026-11-24)
declares no checksum, attestation, cosign, SLSA or minisign verification, so aqua
verifies nothing about the archive beyond what GitHub's TLS gives: the content is
whatever the `rust-v<version>` release asset is when it is downloaded. A replaced
release asset would be accepted. Verifying its SHA-256 (for example through a mise
lockfile with checksums) is an open task in `TASKS.md`.

Consequences: updates come through mise, not `brew upgrade`. ADR-011 supersedes the
original wording "updates are pin bumps": there is no pin. The upstream tag is
`rust-v<version>`; the aqua registry strips the prefix. `tests/placement-policy.sh`
asserts the entry is `"latest"`.

## ADR-010: Opt-in security-scan, cloud and docs profiles; krew plugins

Status: accepted. From the comparison of the operator's older Linux repositories and
setup-dev-mac with this one.

Decision: five opt-in profiles join `VALID_PROFILES`, none in `DEFAULT_PROFILES`, so
the 70-entry default cap (ADR-008) is untouched: `security-scan` (syft, grype,
osv-scanner, trufflehog, dive, cosign, nmap), `cloud` (opentofu, terraform-docs,
terragrunt), `cloud-aws` (awscli, granted), `cloud-azure` (kubelogin) and `docs` (d2,
pandoc). Every formula was checked on 2026-11-24 against `formulae.brew.sh` for an
`x86_64_linux` bottle; CI's formula-availability step now renders all of them.

Deferred, with the reason: `cloud-gcp` is not created. `gcloud-cli` is a cask in
homebrew-core (a macOS archive and installer script) and there is no Linux formula.
`azure-cli` is likewise a macOS-only cask now (its download is the `macos-arm64`
tarball), so `cloud-azure` carries `kubelogin` alone, which is a standalone binary.
Both come from the vendors' signed apt repositories with the vendor-apt machinery, and
both are in `TASKS.md`. setup-dev-mac lists `azure-cli` as a formula; that line does
not resolve today (reported to the operator, not touched from here).

krew: the `kubernetes` profile (default) installs `neat`, `view-secret`, `tree`,
`whoami` and `images` through `run_onchange_after_28_krew-plugins`, a narrow exception
to ADR-003 because krew's index pins each plugin's version and URL. All five publish
linux/amd64. A failed install fails the hook so chezmoi retries it on the next apply,
as the runtimes hook does. `sniff` and `popeye` from the Mac list are not carried:
sniff needs packet-capture privileges in the pod and popeye is stale.

Also: `wget` and `libxml2-utils` join the apt base (the curl-pipe-shell refutation
concerns pipes, not the package), and `docs/DROPPED.md` records tools deliberately
not adopted, so the question is not reopened by accident.

## ADR-011: Install the latest stable versions

Status: accepted. Operator decision, 2026-11-25.

Context: the mise config pinned runtimes to release lines (node 24, go 1.26, ...) and
CLIs to exact versions, so a fresh setup installed software that was already behind.

Decision: the setup installs the LATEST STABLE version of every component. In the mise
config, `node = "lts"` (Node's recommended line), `rust = "stable"` (rustup's channel)
and `"latest"` for go, pnpm, python, maven, gradle, kotlin, `"npm:cline"` and
`"aqua:openai/codex"`. Java keeps three LTS major lines side by side (temurin 25 as the
default, then 21 and 17, each resolving to its latest patch) because a JDK major is a
compatibility boundary; 25 became the default by operator decision on 2026-11-26. `tests/placement-policy.sh` asserts that every `[tools]` entry is one of
those spellings and that no tool carries a hard-coded patch version. Prereleases:
checked 2026-11-25 with `mise latest` and `mise ls-remote`; the python core plugin
hides alphas, the npm backend skips nightly dist-tags and the aqua backend lists
releases only, so `"latest"` is safe for all of them.

Homebrew: `homebrew/brew.lock` still anchors the verified first clone (ADR-004), but
`brew update` runs immediately afterwards, so the installed Homebrew is the latest. The
lock is refreshed when Homebrew releases (TASKS.md).

This departs deliberately from setup-dev-mac ADR-045 ("nothing floats"). It supersedes
ADR-009's "updates are pin bumps" for codex and ADR-003's "mise runtimes" scope (versions are now latest).

Trade-off: reproducibility is traded for currency. Two applies on different days can
install different toolchains, and a new release can break a project until it is
checked. mise still verifies checksums where the backend supports it; the aqua codex
entry declares none (ADR-009, TASKS.md). CI's own tools and GitHub Actions remain
pinned.

## ADR-012: The Windows host repository is exempt from the /mnt check

Status: accepted. From the first real WSL run (setup-dev-win milestone 1 acceptance).

On the `wsl` target `script/verify` fails when it finds git repositories under `/mnt`,
because checkouts on the Windows drives are slow and get the wrong permissions and line
endings. The first end-to-end run failed only that check, on the setup-dev-win checkout
that had just driven the install: that repository runs from Windows PowerShell and must
live on a Windows drive.

`repos_under_mnt` skips a repository whose `remote.origin.url`, without a trailing
`.git` or `/`, ends in `/setup-dev-win`. The URL is read from the repository's config
file with `git config --file`, so a checkout owned by the Windows user cannot trip
git's ownership check. Every other repository on `/mnt` still fails, including one with
no origin and one whose name merely starts with `setup-dev-win`.

## ADR-013: llm-relay, an on-demand bridge to LM Studio on Windows

Status: accepted, 2026-11-26, after a manual test on the WSL acceptance machine.
(Amended by ADR-024.)

WSL in NAT mode cannot reach a Windows service bound to `127.0.0.1`, and LM Studio's
server stays on Windows' loopback ("Serve on Local Network" off). `llm-relay`
(`~/.local/bin`, from `chezmoi/dot_local/bin/executable_llm-relay`) bridges the two with
nothing on a network interface: socat listens on WSL's `127.0.0.1:<port>` (default 1234)
and, per connection, starts the inbox Windows PowerShell through WSL interop, which
connects to `localhost:<port>` on Windows and copies bytes both ways. `localhost` covers a
server bound to IPv4 or IPv6. The operator runs it in a terminal tab when needed (operator
decision: on demand, not a service); `llm-relay --check` sends one request and says
whether LM Studio answered.

Facts from the test: socat rejects an address as long as an inline encoded PowerShell
command, so socat runs this script's `--pump` mode instead; Windows PowerShell writes its
progress and errors as CLIXML on stderr when redirected, so progress is silenced and
errors go to `~/.local/state/llm-relay.log`. The port is checked to be digits in range,
because it is interpolated into the PowerShell command.

Rejected: WSL mirrored networking and LM Studio on all interfaces (ADR-006 and spec 8.2:
both put services on the LAN); a systemd socket unit (more moving parts than the operator
wanted for an on-demand tool; the same `--pump` mode would serve one later); `netsh
portproxy` (flagged by setup-dev-win's posture report). A faster Windows half (a
hash-pinned `ncat.exe`) is an option if PowerShell's per-connection start-up shows.

## ADR-014: Settings carried over from setup-dev-linux

Status: accepted, 2026-11-26, after a settings comparison with the operator's previous
Linux repository (istvano/setup-dev-linux), desktop elements excluded.

The operator chose to carry over:

- **proxyon / proxyoff** (old D012: keep). `~/.config/zsh/proxy.zsh` and
  `~/.config/fish/functions/proxy{on,off}.fish` export `http_proxy`, `https_proxy`,
  `all_proxy` and `no_proxy` in both cases and restore the previous values, unset state and
  export attributes. The values come from a private, unmanaged file
  (`~/.config/proxy/proxy.local.json`, or `$PROXY_SETTINGS`) read by `proxy-settings`, a
  bash and jq port of the old Python reader with the same rules: regular file, owned by the
  user, mode without group or other access, at most 64 KiB, exactly the four string keys,
  http/https/socks5/socks5h URLs with a host, no control characters or duplicate keys.
  Values are never evaluated.
- **Git shortcuts** (old D012: keep "git"). oh-my-zsh stays dropped; its everyday git
  aliases (`gst`, `gco`, `gcb`, `gd`, `gl`, `gp`, `gpf`, `glog`, `grbi` and others, 21 in
  all) come back as zsh aliases and fish abbreviations, kept identical by a test.
- **Java 25 as the default** (old D011): `java = ["temurin-25", "temurin-21",
  "temurin-17"]` (ADR-011 updated).

Also fixed: `dot_gitconfig.tmpl` pointed `core.excludesfile` at `~/.config/git/ignore`,
which the port from setup-dev-mac had not shipped; `chezmoi/dot_config/git/ignore` now
exists.

Not carried over, by operator choice on 2026-11-26: WSL-side VS Code extensions and a
"moving in" runbook (credential restore, `~/.ssh/config.d` host blocks, private
`.npmrc`), together with `CLINE_NO_AUTO_UPDATE` and `UV_PYTHON_DOWNLOADS`. kubectl keeps
following Homebrew's latest; pin it with mise if clusters fall more than one minor behind.

## ADR-015: Go telemetry off, nvim and bat config, aider (parity with setup-dev-mac)

Status: accepted, 2026-11-26, after a Mac, Windows and WSL parity comparison.

1. **Go telemetry off.** `run_after_31_telemetry-optout` ports setup-dev-mac's
   hook 31 (Go and aider; gcloud was added by ADR-016 item 11). Go's telemetry defaults to local-only
   counters, so `go telemetry off` declines to collect at all. The hook finds go with
   `mise which go`, never `mise exec`, because `exec` installs a missing toolchain and a
   telemetry opt-out must not download one; it is a no-op when already off and never
   fatal, because chezmoi stops at the first failing script. A test runs it against a stub
   mise that rejects every subcommand but `which go`. It is `run_after_`, not
   `run_onchange_`: because it exits 0 on failure, chezmoi would record it as done after an
   offline first apply (aider not yet installed) and never apply the aider opt-out later.
   Cheap and idempotent (`mise which`, a marker file, no network once set), it re-checks on
   every apply and so self-heals. Hook 29 stays `run_onchange_`; a missed install is retried
   by the next apply that changes the list, or by `uv tool install` by hand.
2. **nvim and bat configuration.** `dot_config/nvim/init.lua` (plugin-free, built-in
   options only) and `dot_config/bat/config` (Solarized (light), built in to bat; ADR-017) are
   ported unchanged except for the clipboard. Under WSL (`vim.fn.has("wsl")`) nvim sets
   `vim.g.clipboard`: `clip.exe` for copy and `powershell.exe -NoProfile -Command
   Get-Clipboard -Raw` (UTF-8 output, CR stripped) for paste. Both are taken from
   `/mnt/c/Windows/System32` when present, so the bridge survives `appendWindowsPath=false`;
   bare names are the fallback. clip.exe reads the console code page, so non-ASCII copy may
   be garbled (noted in the file). Elsewhere neovim finds its own provider.
3. **aider.** `run_onchange_after_29_uv-tools` runs `uv tool install --force --python 3.12
   aider-chat` for the dev profile, as the Mac does, but UNPINNED: ADR-011 installs the
   latest stable, whereas the Mac pins with `==`. An installed aider is left alone, so a
   re-apply costs no network; `uv tool upgrade aider-chat` moves it. Python 3.12 because
   aider-chat requires below 3.13 and mise's python is `latest`. Its analytics are disabled
   by hook 31 with the Mac's guards: stdin closed (aider otherwise waits for an OpenRouter
   login), `~/.aider/analytics.json` as the marker rather than the exit status, and a
   60-second bound.

Rejected: Homebrew's aider formula (builds numpy and scipy from source, as on the Mac).

## ADR-016: Vendor apt repositories and the linux-target Docker

Status: accepted, 2026-11-26, as part of handing the host-side items of `setup-dev-linux`
over to this repository.

1. **One signed repository per profile, from committed keys.** `apt/vendor.list` is the
   catalogue and `script/apt-vendor` applies it for the selected profiles and the current
   target. Keys are committed under `apt/keys/<key>.asc`; each row carries the key's full
   fingerprint, and the install is refused before any write if the file does not hold
   exactly that one primary key. Nothing is fetched at install time, `apt-key` and the
   legacy trust store are never used, and no download-and-run script is involved.
   Fingerprints:

   | Vendor | Repository id | Fingerprint |
   |---|---|---|
   | Docker | docker | `9DC858229FC7DD38854AE2D88D81803C0EBFCD88` |
   | Microsoft | azure-cli | `BC528686B50D79E339D3721CEB3E94ADBE1229CF` |
   | Google | google-cloud-cli | `35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3` |
   | NVIDIA | nvidia-container-toolkit | `C95B321B61E88C1809C4F759DDCAE044F796ECB0` |
   | Anthropic | anthropic | `31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE` |

2. **One keyring per vendor, one `Signed-By` per URI.** The keyring is
   `/etc/apt/keyrings/<key>.asc` (key ids `docker`, `microsoft`, `google-cloud`,
   `nvidia-container-toolkit`, `anthropic`); the source is
   `/etc/apt/sources.list.d/<id>.sources` in deb822 form, named by repository id. APT
   refuses every source, not just the offending one, when one URI appears twice with
   different `Signed-By` values; the older `setup-dev-linux` hit this with Claude Desktop
   and ChatGPT. So repositories of one vendor share one keyring, and the Anthropic keyring
   is named `anthropic` so a host repository can reuse the same file. `script/apt-vendor`
   scans every existing source for the same URI under another `Signed-By` and stops before
   writing anything, naming the file; an unreadable source file stops the run too, because
   a conflict cannot then be ruled out. It never removes a file it did not write. Files it
   wrote start with a marker line and are rewritten on the next apply. The one exception
   is a file at one of its own `<id>.sources` paths that lacks the marker (Docker's own
   instructions write `docker.sources`): it is first copied with `cp -p` to
   `<id>.sources.<UTC timestamp>.bak`, then replaced, and the copy is logged. APT ignores
   that name silently: `.bak$` is in its default `Dir::Ignore-Files-Silently` list, and
   `sources.list.d` is read only for names ending `.list` or `.sources`.

   Each source also carries `Architectures:` with dpkg's native architecture
   (`dpkg --print-architecture`, `amd64` on the supported machines). Ubuntu Desktop
   enables `i386` as a foreign architecture and none of these vendors publish it, so
   without the field every `apt update` printed a notice per repository (observed on the
   first Ubuntu 26.04 host). An existing source written before this reads as drift
   until the next apply rewrites it.
3. **Suites.** `vendor.list` carries the suite per repository: a literal, or `@codename`
   for the machine's `VERSION_CODENAME`. Checked against the vendors' Release indexes on
   2026-11-26: Docker and azure-cli publish `resolute` (Ubuntu 26.04); Google (`cloud-sdk`)
   and Anthropic (`stable`) are release-agnostic; NVIDIA is a flat repository (suite `/`,
   no components). ADR-002's fallback rule still applies if a release gap appears.
4. **Latest stable, no pins** (ADR-011). Vendor packages install the repository's current
   version; there is no `apt/pins.lock`.
5. **Targets.** Each row names where it may be written. `runtime-docker` works on both
   targets (ADR-018, which lifted the original WSL refusal); `gpu-nvidia` also works on
   both targets since ADR-020 (it was `--target linux` only until milestone L4, and bootstrap
   refused it on `--target wsl`; it now requires `runtime-docker` instead). `cloud-gcp`, `cloud-azure` (azure-cli) and
   `ai-agents` work on both targets.
6. **Docker Engine on the linux target** (`runtime-docker`, `script/docker-setup`).
   Rootful dockerd under systemd, packages `docker-ce`, `docker-ce-cli`, `containerd.io`,
   `docker-buildx-plugin`, `docker-compose-plugin`. Order inside bootstrap: guards,
   apt base, `docker-setup --remove-conflicts`, vendor apt, `docker-setup`. The conflicts
   (`docker.io`, `podman-docker`) are removed before docker-ce is installed so apt never
   has to resolve them; the list is for a fresh machine, and `containerd.io` itself
   conflicts with the distribution's containerd and runc. Docker's documentation lists
   more (`docker-doc`, `docker-compose`, `docker-compose-v2`); extend the list if a
   non-fresh machine hits a file conflict. `/etc/docker/daemon.json` counts as in place
   when it is a JSON object whose `"log-driver"` is `"local"` (parsed with python3; without
   python3 it must equal `{"log-driver": "local"}` exactly), so keys other tools add are
   kept: `nvidia-ctk runtime configure --runtime=docker`, which adds `runtimes.nvidia`
   (the `gpu-nvidia` step), is compatible and is not reverted. Any other file is first
   copied to `daemon.json.backup.<UTC timestamp>`, then replaced with
   `{"log-driver": "local"}`, and a running docker is restarted, which stops running
   containers. Settings in a replaced file are not merged; take them from the backup. The
   operator is added to the `docker` group.
7. **Docker's ports are reachable from the network on this target.** That is the
   operator's decision. No loopback binding is configured, so a published port without a
   `127.0.0.1` host part listens on every interface. This differs from the container
   rule for the other targets and for `setup-dev-mac`, and it applies only here. UFW is
   not a control for it: Docker writes its own iptables rules ahead of UFW's, so UFW does
   not filter Docker's published ports. Restrict exposure in the project's compose file
   or with rules in the `DOCKER-USER` chain. Membership of the `docker` group is
   root-equivalent (anyone in it can bind-mount the host filesystem into a container) and
   takes effect at the next login; the script warns when it adds you.
8. **Claude Code from Anthropic's apt repository.** Profile `ai-agents`, package
   `claude-code` from `https://downloads.claude.ai/claude-code/apt/stable` (suite
   `stable`, component `main`), signed by the key whose user id is "Anthropic Claude Code
   Release Signing". It updates with `apt`, not by self-update.
9. **GitHub Copilot CLI through mise.** `"npm:@github/copilot" = "latest"` in the
   dev-profile mise config, beside cline and for the same reason (ADR-009, ADR-011). It
   authenticates with the operator's own `copilot` then `/login`; nothing is stored.
10. **Other items moved from `setup-dev-linux`.** `azure-cli` (`cloud-azure`) and
    `google-cloud-cli` (`cloud-gcp`), both macOS-only casks in homebrew-core (ADR-010);
    `skopeo` in `runtime-docker`, the one formula of an otherwise empty vendor-apt
    fragment (daemonless image inspect and copy; it needs no daemon or privilege);
    `midnight-commander` and `fastfetch` in `core`, `cilium-cli` and `hubble` in
    `kubernetes`; `vim` in `apt/base.list` (nvim stays the default editor). The NVIDIA
    Container Toolkit is in the opt-in `gpu-nvidia` profile, not part of every Docker
    install. The default profiles stay under the ADR-008 cap. What stays in
    `setup-dev-linux` (desktop applications and their repositories, snaps, GNOME, drivers,
    VS Code extensions) is not carried over.

11. **Telemetry posture** (ADR-006: no tool reports our usage to its vendor, verified
    opt-outs only). gcloud: hook 31 now runs `gcloud config set disable_usage_reporting
    true` when gcloud is present, the verified opt-out `setup-dev-mac` uses (ADR-046 there).
    Claude Code: OpenTelemetry export is opt-in via `CLAUDE_CODE_ENABLE_TELEMETRY`; it is
    left unset, which is the off state, and no variable is set on the chance that it
    helps. GitHub Copilot CLI: not yet audited, so nothing is set and no claim is made
    about it (TASKS.md). Docker Engine, skopeo and the NVIDIA Container Toolkit were not
    audited either; none is known to report usage.

Rejected: Docker's convenience script (`get.docker.com`, a download-and-run script);
Ubuntu's `docker.io` (older, and it conflicts with docker-ce); rootless Docker (a different
networking model, not evaluated for this target); `apt-key` or `/etc/apt/trusted.gpg.d` (trusts a key for every
repository).

## ADR-017: Solarized Light terminal palette, bat follows

Status: accepted, 2026-11-27. Supersedes the bat theme named in ADR-015.

The terminal palette is Solarized Light on every machine. `bat` follows with its built-in
`Solarized (light)` theme (`--theme="Solarized (light)"`, the name printed by
`bat --list-themes`); Catppuccin Mocha is unreadable on a light background. The theme is
built in, so there is still no theme file and no `bat cache --build`. `delta` and nvim need
no setting, because both detect the terminal background. nvim sets no colorscheme.

## ADR-018: Docker in WSL, runtime-docker by default, the container substrate

Status: accepted, 2026-11-29. Narrows spec sections 7.6 and 7.7 and amends ADR-016 item 5.

1. **Docker only inside WSL.** Docker Engine runs in the distro, under systemd, exactly
   as on the linux target (`script/docker-setup`). No Docker Desktop and nothing Docker
   on Windows. `./script/verify` fails the `single container runtime` check on WSL when
   it finds a second endpoint: Docker Desktop's `/mnt/wsl/docker-desktop`, a
   non-default `DOCKER_HOST` or docker context, or `wslc.exe` containers running (a
   missing `wslc.exe` is only logged).
2. **The operator narrowed the spec.** There is no loopback-only `daemon.json`:
   `/etc/docker/daemon.json` stays `{"log-driver": "local"}` on both targets. WSL's NAT
   networking (setup-dev-win ADR-006) and `localhostForwarding` already keep containers
   off the LAN, and Windows reaches a published port at `localhost:<port>`. The Windows
   PATH is kept and `/etc/wsl.conf` is not touched, so the `appendWindowsPath=false` and
   `code` wrapper work that TASKS.md tied to L3 is not needed and is dropped.
3. **runtime-docker is a default profile on both targets**:
   `core,dev,security,kubernetes,backup,runtime-docker`. CI's systemd-less container job
   has no dockerd, so it passes `--profiles core,dev,security,kubernetes,backup`
   explicitly. (`gpu-nvidia` was refused on wsl when this was written; ADR-020 lifted that.)
4. **`--add-profiles CSV`** appends to the recorded profile list (keeping its order),
   backs up `chezmoi.toml`, and refuses `--profiles` together with it, an unknown
   profile and (when this was written; see ADR-020) `gpu-nvidia` on wsl. `plan` prints `Would record profiles: ...`. It is how
   a machine set up before this ADR gains Docker: `./bootstrap apply --add-profiles
   runtime-docker`.
5. **iptables detection fails closed.** Docker needs the iptables backend that works on the
   running kernel. `script/docker-setup` detects the active alternative and, when it is
   the other one, stops with the exact `update-alternatives --set` command; it never switches
   it. `--check` prints `note: iptables not checked: sudo needs a password (run 'sudo -v'
   first)` rather than reporting drift when sudo would prompt; `./script/verify` shows
   that note under the check's `[OK]` line. A TCP daemon listener is refused: a
   `tcp://` entry in `daemon.json` `hosts` or the unit's `ExecStart`, or a
   `ListenStream=` in `docker.socket` that is not a path (socket activation).
6. **The container substrate** (`script/docker-substrate`, run by bootstrap after
   chezmoi) is setup-dev-mac's ADR-037 without the VM, stateless objects only: network
   `k3d-lan` on `172.30.0.0/16`, registry `shared-registry` (container
   `k3d-shared-registry`, created with k3d) on `127.0.0.1:5000`, and a persistent buildx
   builder `dev`. Overrides: `SUBSTRATE_NETWORK`, `SUBSTRATE_NETWORK_SUBNET`,
   `SUBSTRATE_REGISTRY`, `SUBSTRATE_REGISTRY_HOST`, `SUBSTRATE_REGISTRY_PORT`,
   `SUBSTRATE_BUILDER`. Because bootstrap and verify call the script without them, an
   override is kept in `${XDG_CONFIG_HOME:-~/.config}/setup-dev-linux-wsl/substrate.env`.
   That file is parsed, never sourced: `NAME=value` lines (blank lines and `#` comments
   allowed), only the six names, values matching `^[A-Za-z0-9._:/-]+$`, a later line
   winning; it must be a regular file the operator owns that is not group- or
   world-writable. Anything else fails closed with the line number. The environment
   wins over the file, the file over the defaults. The registry exists only with the
   `kubernetes` profile. Apply checks the subnet against `ip -4 route` (default routes
   skipped) and refuses an overlap, printing the command that records another subnet
   and the re-run. It starts a stopped registry. It never deletes or recreates
   anything: drift exits 1 and prints the fix command, with `--profiles <CSV>`
   appended. Modes: apply, `--dry-run`, `--status`, `--verify`, `--check`. Clusters and
   anything with data stay project-owned (ADR-010); a project's `k3d.yaml` points at
   the substrate (OPERATIONS, Docker).
7. **First run before the docker group is active.** Group membership applies to new
   sessions, and Ubuntu 26.04 has neither `sg` nor `newgrp`. Until then the substrate
   runs Docker as the operator through `sudo -u <self> -g docker --`, never as root.
   `./script/verify` exports `DOCKER_GROUP_NONINTERACTIVE=1` so it never prompts. When
   sudo runs without a password, verify really checks "Docker usable" and "container
   substrate" through `sudo -n -u <self> -g docker`. When sudo would ask for one, each
   passes with `not checked: needs sudo (run verify from a new session)` shown indented
   under its `[OK]` line. A passing check shows every output line that starts with
   `not checked:` or `note:` that way (docker-setup's iptables note too) and hides the
   rest. The substrate's read-only modes (`--verify`, `--check`, `--status`,
   `--dry-run`) default to the same `DOCKER_GROUP_NONINTERACTIVE=1` unless the caller
   set it, so `./bootstrap plan` never prompts either; apply may. The group message
   names a new tab or `wsl --terminate <distro>`.

Rejected: Docker Desktop (a second endpoint, Windows-side state, licensing); a loopback
`daemon.json` (breaks inter-container and Windows access for no exposure the NAT does
not already cover); editing `wsl.conf` to drop the Windows PATH (the operator keeps it);
a service with data in the substrate (ADR-010).

## ADR-019: Agent policy: the Mac's MCP catalogue for Claude Code and Codex

Status: accepted, 2026-11-29. Closes L5.

1. **One catalogue, three copies.** `mcp/catalogue.json` is setup-dev-mac's approved MCP
   set (its ADR-029): `context7`, `fetch`, `git`, `sequential-thinking`, `atlassian`,
   `slack`, each an exact command with a pinned version. The Mac's
   `mcp/managed-settings.json` and setup-dev-win's copy carry the same commands. No
   repository can see another, so a pin bump is made by hand in all three (OPERATIONS).
   Each repository's test asserts its own catalogue is pinned and well-formed.
2. **`script/agent-policy --profiles CSV [--check]`** renders the catalogue for each agent
   and installs what differs. `ai-agents` selected: `/etc/claude-code/managed-settings.json`.
   `dev` selected: `/etc/codex/requirements.toml`. Neither: nothing to do. Bootstrap runs it
   as step "agent policy" after "Homebrew packages"; `./script/verify` runs `--check`,
   which needs no sudo and changes nothing.
3. **Claude Code file.** Exactly the Mac's three keys in the Mac's format:
   `allowManagedMcpServersOnly: true`, `allowedMcpServers` (one `serverCommand` per server,
   in catalogue order) and `deniedMcpServers: []`. It is byte for byte the Mac's file.
   `wslInheritsWindowsSettings` is not written: Claude Code honours it only from a Windows
   admin source.
4. **Codex file.** `requirements.toml`'s `[mcp_servers.<name>]` is an allowlist on name and
   identity; a configured server not listed, or whose identity differs, is disabled. Each
   server is written under `[mcp_servers.<name>.identity]` as an inline
   `command = { executable = ..., args = [ { match = "exact", value = ... }, ... ] }`: an
   exact `executable` and `args` as an ordered list of `exact` matchers, one per argument
   (OpenAI: "The executable, argument count, and argument order must match."). The
   string form of `identity.command` is never written: it ignores the arguments, so it
   would allow any version of the package. An `[mcp_servers]` header is always written, so
   an emptied catalogue disables every server instead of removing the allowlist. Source:
   the Codex config reference and managed-configuration pages, now served from
   learn.chatgpt.com (read 2026-11-29); the header of `script/agent-policy` quotes them.
5. **Safe installation.** The catalogue is validated first (pinning rules of the Mac's
   `tests/mcp-policy.sh`), both renders are parsed back (json, tomllib) and compared with
   the catalogue before anything is installed: a managed settings file that does not parse
   makes Claude Code refuse to start. Files are `0644 root:root`; a differing existing file
   is copied to `<file>.backup.<UTC timestamp>` first; nothing is ever deleted. It needs
   python3 3.11+ (standard library only), which is why `python3` is in `apt/base.list`.
6. **WSL.** Here `/etc` is root-writable by the operator, so the files are a fallback; the
   real control for Claude Code in `dev` is setup-dev-win's Windows policy,
   `C:\Program Files\ClaudeCode\managed-settings.json` with `wslInheritsWindowsSettings:
   true`. With that set, Claude Code reads `/etc/claude-code` only when no Windows admin
   document is present, so on a machine with the Windows policy the Linux file is inert for
   Claude Code. `./script/verify --target wsl` prints an INFO line saying whether the
   Windows file is seen at `/mnt/c/Program Files/ClaudeCode/managed-settings.json` and
   mentions the key. It parses the file with python3 (top-level key, last duplicate wins;
   unreadable or malformed counts as not found): it reports, it never enforces, and it is never
   counted as a failure.
7. **Version.** `wslInheritsWindowsSettings` appears in Claude Code's changelog under 2.1.118
   ("WSL on Windows can now inherit Windows-side managed settings via the
   `wslInheritsWindowsSettings` policy key"). Anthropic's settings reference does not state
   a version for it. The apt-installed Claude Code is newer than that, but verify does not
   check the installed version against it.
8. **Policy bounds, the operator adds.** The policy allows catalogue servers only; it does
   not install any. Servers are still added by `claude mcp add` and `~/.codex/config.toml`.
   Codex matches the executable exactly, so a server configured with a full path to `npx` is
   disabled; configure it as `npx`.
   **Effect on existing servers:** after the first apply every Claude Code MCP server
   outside the catalogue is refused, plugin-supplied servers (often unpinned `npx -y ...`)
   and every HTTP/SSE server included, since there are no `serverUrl` entries (ADR-023
   adds one); in Codex a
   server is disabled unless its table name equals the catalogue name and its executable
   and args match exactly. `claude mcp list` and Codex's disabled-server report show what
   was blocked, and the apply step logs a notice when it installs or replaces a file.

Rejected: the Codex string-form `identity.command` (ignores arguments); a local copy of the
Mac's file that is edited by hand (drifts); a shared repository for the catalogue (not
justified for six servers); Linux-side enforcement on WSL (the operator owns `/etc`).

## ADR-020: GPU in WSL: the Container Toolkit, gpu-check, CUDA as an opt-in profile

Status: accepted, 2026-11-29. Closes L4. Narrows spec section 7.8. Design:
`docs/superpowers/specs/2026-11-29-gpu-design.md`.

**Context.** The operator runs GPU workloads such as ollama in containers inside the `dev`
distro, on an RTX 4090 in an eGPU attached to the Windows host, and wants the same to work
for any NVIDIA GPU (built-in, desktop, external, several) and to provision cleanly with
none. The repository supplies the path from the container to the GPU and a check of
whether that path works now; model servers are project services.

**Facts measured on the machine (2026-11-29, eGPU attached).** Windows `nvidia-smi.exe`:
driver 621.24, CUDA UMD 13.5. In the distro `/usr/lib/wsl/lib/nvidia-smi` sees the same GPU
on the same bus but reports 620.73.02: the Linux user-mode library version differs from
the Windows driver version for the same driver, so versions are never compared across the
two. `/usr/lib/wsl/lib` carries `libcuda.so*` and `libnvidia-ml.so.1` from the Windows
driver. No NVIDIA or CUDA package was installed and Docker had only `runc`.

| | no GPU | GPU present |
|---|---|---|
| `nvidia-smi.exe -L` | exit 4, "NVIDIA-SMI has failed because you do not have sufficient permissions. Please try running as an administrator." | exit 0, `GPU 0: NVIDIA GeForce RTX 4090 (UUID: GPU-...)` |
| `nvidia-smi -L` (Linux) | exit 255, "Failed to initialize NVML: N/A" | exit 0, the same UUID |
| Windows PnP, Display class, present only | only `PCI\VEN_8086...` (Intel) | adds `PCI\VEN_10DE&DEV_2684...` |

**Approaches.** A: the Container Toolkit and Docker configuration only, no CUDA toolkit
(chosen). B: the spec as written, A plus the CUDA toolkit: several GB and an `nvcc` no
container workload uses, and a toolkit version tied to the Windows driver's CUDA version,
which every driver update can break. C: A now, CUDA later; the operator asked for the
CUDA toolkit as a separate profile now, so it is built as `gpu-cuda` rather than left as a
TASKS note.

**Decisions.**

1. **Profiles.** `gpu-nvidia` (opt-in) is the NVIDIA Container Toolkit on both targets and
   requires `runtime-docker`: bootstrap refuses it without, before any change, on both
   targets. `gpu-cuda` (opt-in, both targets) is the CUDA toolkit; it needs neither
   `gpu-nvidia` nor Docker. Both are added later with `./bootstrap apply --add-profiles`.
   The ADR-002 release fallback rule covers `gpu-cuda`'s repository as it does
   `gpu-nvidia`'s.
2. **Docker configuration: `script/gpu-setup`.** NVIDIA's install guide
   (https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html,
   read 2026-11-29) prescribes `sudo nvidia-ctk runtime configure --runtime=docker` then
   `sudo systemctl restart docker`, with no CDI step for Docker (CDI is for Podman) and no
   WSL-specific step. gpu-setup runs exactly that. It restarts Docker when `daemon.json`
   changed or the running Docker lacks the `nvidia` runtime, so a failed restart heals on
   the next apply. `docker-setup` keeps the `runtimes` key it adds (ADR-016 item 5).
3. **`gpu-setup --check` goes through `docker_group_run`, non-interactively.** On a first
   install the operator's docker group is only pending in the running session (ADR-018
   item 7), so a plain `docker info` would fail and end the first apply red. The check runs
   `sudo -n` as the operator, never root, and prints a `not checked:` line when that would
   prompt, as `docker_usable` does. Reading `runtimes.nvidia` from `daemon.json` instead was
   rejected: it does not prove dockerd loaded it. (Builder's call, recorded.)
4. **No Linux display driver.** `cuda`, `cuda-drivers*`, `nvidia-open*` and
   `nvidia-driver-*` are never installed by this repository, and a test refutes them in
   `apt/vendor.list`. On WSL a Linux driver breaks the GPU that `/usr/lib/wsl/lib`
   provides. `gpu-cuda` installs `/etc/apt/preferences.d/nvidia-cuda.pref`
   (`apt/preferences/nvidia-cuda.pref`, 0644, `Pin-Priority: -1`, origin
   `developer.download.nvidia.com`) for `cuda cuda-drivers* nvidia-driver-* nvidia-open*
   nvidia-headless-* nvidia-utils-* nvidia-kernel-* libnvidia-* nvidia-container-toolkit*`. This is wider than the
   design's list (a controller ruling): on WSL `nvidia-headless-*`, `nvidia-utils-*`,
   `nvidia-kernel-*` and `libnvidia-*` from that origin would overlay the Windows-provided
   libcuda too. The CUDA repository also publishes the Container Toolkit family
   (`nvidia-container-toolkit`, `nvidia-container-toolkit-base`, `libnvidia-container1`,
   `libnvidia-container-tools`), and the toolkit depends on `libnvidia-container-tools` at
   an exact version, so a CUDA mirror ahead of GitHub would break apt-vendor's install with
   unmet dependencies. The whole family is therefore kept on the origin `gpu-nvidia`'s row
   names (`nvidia.github.io`), which its key assert covers; the pin blocks `libnvidia-*` and
   `nvidia-container-toolkit*` from the CUDA origin only. The pin is scoped to
   the CUDA origin, so on `--target linux` the distro's own driver from Ubuntu's archive is
   untouched.
5. **No `cuda-keyring`.** The CUDA repository's key is committed as `apt/keys/nvidia-cuda.asc`
   with its fingerprint asserted, like every vendor key (ADR-016); a package that installs
   its own key bypasses that assertion, and the .deb also ships a pin of priority 600 that
   is not wanted. Key: https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2604/x86_64/60DF8A40.pub,
   fetched 2026-11-29, fingerprint `14BAFBC7562AD710CA04E69905FBB6DA60DF8A40` (Kitmaker
   (Ubuntu 26.04), RSA 4096); the key inside NVIDIA's `cuda-keyring_1.1-1_all.deb` has the
   same fingerprint (the .deb was unpacked in a scratch directory, nothing executed). The
   repository is flat (`deb ... x86_64/ /`) and ships a 26.04 index, so ADR-002's fallback
   was not needed. The package is the unversioned `cuda-toolkit` metapackage, newest stable
   (ADR-011), which depends on no driver.
6. **Vendor structure.** `script/lib/gpu.sh` is vendor-neutral (profile to vendor mapping,
   PCI vendor-id names, display adapter listing: Windows PnP on wsl, sysfs on linux).
   `script/lib/gpu-<vendor>.sh` holds one vendor's `gpu_vendor_state_<vendor>` and
   `gpu_vendor_container_<vendor>`. A test asserts every vendor the mapping can return has
   both, so a half-added vendor fails the suite. `gpu-check` validates each `--vendors`
   entry against `^[a-z0-9]+$` before sourcing, so the argument cannot name a path.
7. **Windows GPU presence comes from PnP, never from `nvidia-smi.exe`'s message.** The "no
   GPU" message is the text a genuine permissions fault prints too. Presence is a present
   Display-class device whose InstanceId starts `PCI\VEN_10DE` (case-insensitive), matched
   on the id and not the name. With no such device and no Linux `nvidia-smi` at all
   (Intel- or AMD-only host), the state is `absent`. Each Windows interop call runs under
   `GPU_CHECK_TIMEOUT` (default 30 s) because interop can stall.
8. **GPUs are compared by UUID, never by driver version.** From `nvidia-smi -L` and
   `nvidia-smi.exe -L` (`UUID: (GPU-[0-9a-fA-F-]+)`); nothing assumes GPU 0 or a single GPU.
   The design's `--query-gpu=uuid,name,pci.bus_id` is replaced by `-L`, which both
   binaries print identically and which carries the UUID and name.
9. **Probe image `ubuntu:26.04`, no digest.** `gpu-check --container` runs
   `docker run --rm --gpus all ubuntu:26.04 nvidia-smi -L`; the Container Toolkit injects
   `nvidia-smi`, so the image is plain. No digest, per ADR-011 (newest stable, nothing
   pinned): this repository pins no image and the probe runs nothing but the injected
   binary. Not run by verify (no image pulls there). (Builder's call, recorded.)
10. **verify.** With `gpu-nvidia`, inside the runtime-docker block, it runs
    `gpu-setup --check`. With any vendor selected (`gpu_vendors_for_profiles` non-empty,
    outside that block so `gpu-cuda` alone is checked) it runs `gpu-check`: `absent`
    passes and its `note:` lines show under [OK]; `stale` and `failed` fail with the
    output.
11. **CUDA toolkit newer than the driver.** With `/usr/local/cuda/version.json` present
    and the GPU present, the toolkit's version is compared with the driver's `CUDA Version`
    from the `nvidia-smi` header; newer prints `note: CUDA toolkit X.Y is newer than the
    driver supports (Z.W); update the NVIDIA driver`, never a failure. The wording names the
    driver, not the Windows driver, because it applies to both targets.

**Deviation from spec 7.8.** The spec installed the CUDA toolkit with `gpu-nvidia`. Here
`gpu-nvidia` is the Container Toolkit only and the toolkit is `gpu-cuda` (approach C),
installed through the key-asserting vendor mechanism instead of `cuda-keyring`.

**Not in scope.** AMD (ROCm) and Intel (oneAPI) containers: their adapters are listed as
`note: other GPUs (not used by containers): ...`, nothing is installed. CDI-only or rootless
setups; Kubernetes GPU scheduling. The Windows NVIDIA driver is a manual install (spec
7.2); reporting it is a setup-dev-win verify task (TASKS.md).

Rejected: a Linux driver or `cuda-drivers` on WSL; `cuda-keyring`; reading the `nvidia-smi.exe`
permissions message as "no GPU"; comparing driver versions across Windows and Linux; a
verify that fails when no NVIDIA GPU is present.

## ADR-021: test-install runs in a throwaway machine

Status: accepted, 2026-11-30; hardware acceptance passed 2026-12-02 (setup-dev-win test-vm, TASKS L6). Closes the `test-install` half of L6. Design:
`docs/superpowers/specs/2026-11-30-test-vm-design.md` (shared with setup-dev-win).

**Context.** Nothing proved that a first install works from nothing. `./bootstrap` changes
the machine it runs on, so the proof needs a machine that can be thrown away, and it must
need no human between starting it and reading the result.

**Decisions.**

1. **Each repository owns its half.** `script/test-install` here defines what a good
   install is and runs in any throwaway Linux. The Hyper-V harness that creates the VM and
   runs `test-install` in it lives in setup-dev-win (setup-dev-win's `script/test-vm.ps1` (W6, setup-dev-win PR #12);
   setup-dev-win's W6 ADR), not here: Hyper-V needs Windows administration rights and this repository does not
   manage Windows. L6's acceptance is that harness's run, not a local one.
2. **The marker rule.** `test-install` refuses (via `die`) unless `/etc/setup-dev-test-machine`
   exists or `SETUP_DEV_TEST_MACHINE=1`, and refuses as root. The harness writes the marker
   through cloud-init; another throwaway (a disposable WSL distro, say) sets the variable.
   `TEST_INSTALL_MARKER` moves the marker path for the repository's tests only.
3. **Steps.** `./bootstrap apply --target linux --non-interactive --git-name "setup-dev test"
   --git-email "test-install@example.invalid"` (plus `--profiles CSV` when given); the same
   command again (idempotence); `./script/verify --target linux` in a new login shell
   (`sudo -n -u USER -i`, so the docker group bootstrap added is active, as it would be at
   the next real login); then the smoke step. First it checks that `$HOME` is the passwd
   home of the user (`getent passwd`), which `sudo -i` will use, else `FAIL (bootstrap)`.
   Before bootstrap it waits, bounded, for cloud-init (`TEST_INSTALL_CLOUDINIT_TIMEOUT`,
   default 1800 s). The harness launches it with `systemd-run --no-block`, outside
   cloud-init's final stage, because run from `runcmd` that wait would wait for the stage
   running it; if test-install finds itself inside `cloud-final.service` anyway (its own
   cgroup), it skips the wait with `note: running inside cloud-init's final stage; not
   waiting for cloud-init`. It then checks that passwordless sudo works, so a failing sudo
   is never read as "no lock", stops `apt-daily.timer`, `apt-daily-upgrade.timer` and
   `unattended-upgrades.service` (`sudo -n`; a unit that will not stop is a `note:`, not a
   failure) so no periodic apt job takes the lock mid-bootstrap, and waits for the dpkg and
   apt locks (`fuser` under `sudo -n` when present, else a process check, unattended-upgrades
   matched by command line because its truncated name is also the permanent
   `unattended-upgrade-shutdown`'s; 600 s). For the lock taken anyway, `script/apt-base` and
   `script/apt-vendor` pass `-o DPkg::Lock::Timeout=600` to every `apt-get`, which waits
   instead of failing, on real machines too.
4. **The result line is the interface.** The last line printed is exactly
   `setup-dev-test-install: PASS` or `setup-dev-test-install: FAIL (<step>)`, `<step>` one
   of `bootstrap`, `second apply`, `verify`, `smoke`; exit 0 only for PASS. An EXIT trap
   prints `FAIL (internal)` if an unexpected error ends the script before any result.
   A step that cannot run is FAIL or an explicit `not checked:` line, never silence:
   `not checked: smoke (runtime-docker not selected)`, `not checked: k3d cluster
   (kubernetes profile not selected)`, and for the test-only hook
   `not checked: smoke (TEST_INSTALL_SKIP_SMOKE)`.
5. **The subnet clash.** Hyper-V's Default Switch re-picks its subnet in 172.16.0.0/12 at
   each host boot, sometimes inside the substrate's default `172.30.0.0/16`, which
   `docker-substrate` refuses. `test-install` reads `ip -4 route`; if `172.30.0.0/16` is
   free it is tested unchanged, else it picks the first free /16 of 172.31, 172.29, 172.28
   ... 172.16 and prints `note: substrate subnet overridden to <cidr> (Default Switch uses
   <its subnet> this boot)`. No route listing, or no free /16, is `FAIL (bootstrap)`.
   Route parsing is one library, `script/lib/routes.sh`, used by both this script and
   `docker-substrate`, so the two cannot drift. The override
   (`SUBSTRATE_NETWORK_SUBNET`) travels to each step by environment: exported for the two
   bootstrap runs, and set inline in the `sudo -n -u USER -i bash -c` command for verify,
   because sudo resets the environment. It is **not persisted**: `docker-substrate`
   never writes `substrate.env` (it prints the line for the operator to add), so the
   override lives only in this run. Smoke needs only the network's name, which bootstrap
   created with the overridden subnet, so it does not need the override itself.
6. **The smoke step** (operator decision) proves Docker really runs, in a new login shell,
   entered through `smoke_main` in `script/lib/test-install.sh`. It activates Homebrew
   there (k3d and kubectl come from Homebrew, as in verify), reuses `docker-substrate`'s
   `load_settings` for the network and registry names (an operator's `SUBSTRATE_NETWORK`,
   `SUBSTRATE_REGISTRY` and `SUBSTRATE_REGISTRY_PORT` arrive as `smoke_main`'s literal
   arguments, since sudo resets the environment), and bounds
   every call (`curl --max-time`, `kubectl --request-timeout`, `timeout` on `docker run`).
   With `kubernetes` selected it creates the k3d cluster `test-install-smoke` on the
   substrate network, waits for every node `Ready`, and deletes it; then it runs
   `docker run -d --name test-install-web -p 127.0.0.1:8080:80 nginx:stable`, fetches
   `http://127.0.0.1:8080/` and removes the container. Both are removed on failure and on
   interruption. **Dependency:** the `nginx:stable` and k3s images come anonymously from
   Docker Hub, whose limit is about 100 pulls per 6 hours per public IP; a few runs a day
   stay well inside it, and a rate-limited pull is `FAIL (smoke)`. k3d also pulls its own
   `k3d-proxy` and `k3d-tools` images from ghcr.io, so a ghcr.io outage is `FAIL (smoke)` too. The tag is the design's;
   this is a throwaway check, not a pinned workload.
7. **Operator-facing and test-only knobs.** Operator-facing: `SETUP_DEV_TEST_MACHINE`,
   `--profiles`, and `TEST_INSTALL_CLOUDINIT_TIMEOUT` (an override the operator may use on a
   slow first boot; tests use it too). Test-only (they exist so the repository's tests need no VM):
   `TEST_INSTALL_MARKER`, `TEST_INSTALL_ROUTES_CMD`, `TEST_INSTALL_SKIP_SMOKE`,
   `TEST_INSTALL_LOCKS_HELD_CMD`, `TEST_INSTALL_LOCK_FILES`, `TEST_INSTALL_LOCK_TIMEOUT`,
   `TEST_INSTALL_LOCK_INTERVAL`, `TEST_INSTALL_CGROUP_FILE` and the
   `TEST_INSTALL_SMOKE_*` intervals and timeouts.

**Lesson: nothing with a `$` goes through `sudo -i`.** With `-i`, sudo and sudo-rs (Ubuntu
26.04's) rebuild the command as `$SHELL -c '...'`, backslash-escaping every character but
letters, digits, `_`, `-` and `$`. A `$` is therefore expanded by the login shell, in the
environment sudo reset: the first smoke command passed `"$NETWORK"` that way and would have
run `k3d cluster create --network ""` on every real run. Values go in as literals
(`printf %q`); `as_login_user` refuses a command containing `$`; the tests' fake sudo
escapes as sudo does, and a static test refutes a literal `$` in what reaches it.

**Consequences.** CI covers the scripts' logic with mocks (`tests/test-install.sh`); the
real run is on the operator's machine, since GitHub's Windows runners offer no Hyper-V. A
PASS says a fresh Ubuntu `--target linux` install completes, repeats and verifies, and that
a cluster and a loopback container run; it says nothing about WSL, GPU or a Windows guest.

Rejected: running test-install on the operator's own machine; everything in setup-dev-win
(the acceptance logic belongs with this repository); driving Hyper-V from here through
`powershell.exe`; a hand-built clash check duplicated beside `docker-substrate`'s (shared
instead); `flock` for the apt lock probe (dpkg takes fcntl locks it cannot see).

## ADR-022: update-report: what an update would change, read-only

Status: accepted, 2026-11-30. Closes the `update-report` items of L6. Design:
`docs/superpowers/specs/2026-11-30-update-report-design.md`.

**Context.** This repository installs the newest stable of almost everything (ADR-011), so
most staleness is "waiting to upgrade". The few things it pins go stale silently: Homebrew's
release in `homebrew/brew.lock`, the MCP packages in `mcp/catalogue.json`, and the tools
CI installs. setup-dev-mac has a `script/update-report` for the same reason.

**Decisions.**

1. **A read-only report, not a gate.** `script/update-report` never uses sudo, never
   installs, upgrades, bumps or deletes anything, and exits 0 unless the script itself
   fails. Tests refute `sudo`, `apt-get install|upgrade|remove`, `brew install|upgrade|
   uninstall`, `mise install|use` and `rm -rf`. It runs as the operator and refuses root.
2. **The network is required, and so it is not part of verify.** `script/verify` must work
   offline, so the checks live here. A source that cannot be reached prints
   `not checked: <what> (<why>)`, never silence and never a pass. One connection failure
   (host unknown, refused, timed out) short-circuits the remaining network checks as
   `not checked: ... (network unreachable)`. A GitHub rate limit is its own reason, never
   read as "no release". A 200 that is not JSON is `response was not JSON`. A catalogue
   launcher with no known registry is `no registry for <launcher>`; a catalogue or
   workflow directory that yields no pins is `none parsed`. "Nothing waiting" is claimed
   only when every source of that section answered.
3. **Five sections, in this order:** `== Declared but not installed ==`,
   `== Waiting to upgrade ==`, `== Pinned tools ==`, `== MCP catalogue ==`,
   `== CI toolchain ==`. Profiles and shell come from the chezmoi data `./bootstrap`
   recorded, as verify reads them; without it the script stops with the same guidance.
4. **Waiting to upgrade is limited to what is declared:** Homebrew formulae in the rendered
   Brewfile, apt packages in `apt/base.list` and the selected `apt/vendor.list` rows, and
   mise runtimes through `mise outdated --no-header`. Not `--json`: its object is keyed by
   tool name, so `java = ["temurin-25", "temurin-21", "temurin-17"]` collapses into one
   entry. The plain rows are read from stdout only (mise writes "All tools are up to date"
   to stderr, so empty stdout is current) and the exit status alone decides failure. mise
   runs from `$HOME`, so a project's `mise.toml` is not read, under `timeout 120`, which
   bounds its own network. Only declared names are matched, so a newer dependency of a
   declared package (a metapackage's, say) is not listed. The apt and Homebrew listings
   are as fresh as the last `apt update` and Homebrew auto-update; the report refreshes
   neither (`HOMEBREW_NO_AUTO_UPDATE=1`), and with no apt package lists it says so.
5. **Pins are compared to stable releases only.** A stale pin is a `warn` with the bump
   instruction; a current one is `success`. A "latest" with a `-` suffix is not offered
   (`not checked: ... (latest is a prerelease: ...)`), and a prerelease is never newer than
   its own base. GitHub's `/releases/latest` excludes prereleases and PyPI's
   `info.version` is the newest stable; npm's `latest` dist-tag is normally stable, and a
   `-` suffix is refused regardless.
6. **Two copies of the MCP catalogue, compared.** Each repository keeps its own catalogue
   (ADR-019). The report fetches setup-dev-mac's `mcp/managed-settings.json` from `main` and
   compares the ordered `serverCommand` arrays as exact JSON: a reordered file is not
   divergence, reordered arguments are. It reports; reconciling is the operator's.
7. **GITHUB_TOKEN, if set, lifts the 60 requests an hour limit.** It reaches curl on stdin
   as a config line, never on argv where `ps` shows it, and only for `api.github.com`.
8. **Warnings go to stdout** (not common.sh's stderr), so `script/update-report > file`
   keeps each warning with the details under it.
9. **No cleanup section.** This repository never removes packages, so there is nothing to
   list; setup-dev-mac's equivalent has no counterpart here.
10. **Test seams.** `MCP_CATALOGUE`, `BREW_LOCK`, `WORKFLOW_DIR` and `APT_LISTS_DIR`
    override the catalogue, the Homebrew pin file, the CI workflows and apt's package
    lists for the tests only; they are not operator settings.
11. **A mise row whose current version equals its latest is not waiting.** mise lists a
    channel that resolves to itself (`rust stable stable stable`) as outdated, although
    an upgrade would change nothing. Counting it made the all-clear unreachable on any
    machine with Rust, so such rows are skipped. (Added 2026-11-30.)
12. **A pin the registry has withdrawn is stale, whatever its number says.** When the
    pinned version's npm metadata carries a non-empty `versions[<pin>].deprecated`, the
    report warns `<package> <pin> is deprecated on npm: <message>; latest is <latest>`
    with the bump instruction, without consulting the version comparison. PyPI's JSON
    exposes `yanked` per file of `releases[<pin>]`, so a yanked pin is reported the same
    way (`is yanked on PyPI`, with its `yanked_reason` when there is one). The case that
    exposed the gap: `@modelcontextprotocol/server-sequential-thinking` returned from date
    versions to semver and npm deprecated every date version, so the pinned 2026.7.4
    compared higher than the new latest 2.2.0 and the report called it current.
    (Added 2026-11-30.)

Rejected: folding the checks into verify (it must not need the network); a CI job (it
cannot see the installed machine); an auto-bump or lock-file writer (a pin changes by a
reviewed commit).

## ADR-023: Atlassian by URL; mcp-remote removed

Status: accepted, 2026-11-30. Follows setup-dev-mac ADR-059 and setup-dev-win ADR-032.
Design: `docs/superpowers/specs/2026-11-30-atlassian-direct-design.md`. Supersedes
ADR-019 point 1 and points 3-4 only where they describe every entry as a command, and point 8 only where
it says the catalogue has no `serverUrl` entry. ADR-019 is otherwise unchanged.

1. **Two entry kinds.** `atlassian` was `npx -y mcp-remote@0.17.2 https://mcp.atlassian.com/v1/sse`,
   a local stdio proxy for a remote server. It is now `{ "name": "atlassian", "url":
   "https://mcp.atlassian.com/v2/mcp" }`, and both agents connect to it directly. A
   catalogue entry is exactly `{name, command}` or `{name, url}`. A URL must be https, hold
   no `*`, and hold no whitespace or control character; `script/agent-policy` refuses
   anything else before it renders. Atlassian moves v1 usage onto the v2 tools on
   2027-03-01, so v2 is the endpoint to be on.
2. **Claude Code.** A URL entry renders as `{ "serverUrl": "..." }`, so
   `managed-settings.json` stays byte for byte the Mac's file.
3. **Codex.** A URL entry renders as `[mcp_servers.atlassian.identity]` with
   `url = "https://mcp.atlassian.com/v2/mcp"`. That is the plain-string form, the only TOML
   syntax OpenAI's managed-configuration page shows (`identity = { url =
   "https://example.com/mcp" }`). The page says URL rules support exact, prefix and regex
   matching but documents no TOML for a matcher table, so none is written. Verify the
   string form is an exact match by hand (TASKS).
4. **update-report.** The URL entry has no version to compare, so the MCP section prints
   `not checked: atlassian (remote URL, no version pin)` and makes no network request for
   it. Its comparison with the Mac's file treats the entry as `{"serverUrl": ...}`.
5. **mcp-remote review.** Version 0.17.2 was reviewed on 2026-11-30. The repository moved
   from geelen/mcp-remote to punkpeye/mcp-remote in 2026-08. The review found no malicious
   code and no telemetry, and one Medium: proactive token refresh (`doRefreshTokens` in
   `src/lib/node-oauth-client-provider.ts`) sends the refresh token to the currently
   advertised authorization server without checking it against the token's issuer. The v2
   endpoint needs no proxy: it answers 401 with `resource_metadata`, names one
   authorization server on auth.atlassian.com, supports dynamic client registration and
   PKCE S256, and issues refresh tokens, so each client does the OAuth itself. Removing
   the proxy removes the issue and a package that ran as the user.
6. **Operator effect.** The old stdio servers no longer match. Migration is in OPERATIONS,
   "Moving Atlassian off mcp-remote".

Rejected: a Codex matcher table for the URL (undocumented TOML); keeping mcp-remote at
a newer pin (the proxy is the thing being removed); pinning v1 (Atlassian retires it).

## ADR-024: llm-relay serves containers through the Docker gateways

Status: accepted, 2026-12-01; operator acceptance passed 2026-12-02 (TASKS W7a). Amends ADR-013 (the relay no longer listens on
`127.0.0.1` alone). Design: `docs/superpowers/specs/2026-12-01-llm-relay-containers-design.md`.

A container's `127.0.0.1` is its own, so the loopback relay of ADR-013 is invisible to a
container on a Docker bridge and to a pod in a k3d cluster. Both need LM Studio.

1. **Chosen (A): the same relay, also on two gateway addresses.** `llm-relay` listens on
   `127.0.0.1` plus the IPv4 gateway of the Docker network `bridge` and of
   `${SUBSTRATE_NETWORK:-k3d-lan}`, read from `docker network inspect`. One socat runs per
   address, each with the same `--pump` mode and the same Windows half. Containers reach it
   as `host.docker.internal` (Docker run with
   `--add-host=host.docker.internal:host-gateway`, which resolves to the `bridge`
   gateway) and as `host.k3d.internal` (k3d adds that name to its clusters, pointing at
   the gateway of the cluster's network).
2. **Private-address rule.** A gateway is bound only if it is a private IPv4 address:
   10/8, 172.16/12 or 192.168/16, written without leading zeros. Anything else is skipped
   with a warning, so a mis-set network can never put the relay on a public address.
   Duplicates are bound once. If a network is missing or docker is unusable, the relay
   listens on loopback only, as before.
3. **Lifetime.** Ctrl+C, or any one listener exiting, stops them all, and a listener
   failure makes the command exit non-zero. Connections already open when Ctrl+C is
   pressed are expected to drain on their own, as each `--pump` process ends when its
   connection closes; acceptance checks this.
4. **Exposure.** The gateway addresses exist only inside the WSL VM. WSL's NAT keeps them
   off Windows and off the LAN. Any container on any non-internal network of the WSL Docker
   daemon, any pod of any k3d cluster, and every WSL process can reach both gateway
   listeners and so LM Studio, with no authentication: traffic to the host's own address
   takes the INPUT path, and Docker's inter-bridge isolation filters only forwarded
   traffic. That is the intent. The addresses are not reachable from Windows or the LAN. The port rule, `--check` and the Windows
   half are unchanged.

Rejected:

- **B, `docker run --network host`.** It does not help a pod in a k3d cluster, and a
  container sharing the WSL network namespace would have its `0.0.0.0` ports visible to
  Windows.
- **C, LM Studio "Serve on Local Network" plus a Windows Firewall rule.** It puts the
  server on the LAN interface, which ADR-013 refuses. It stays an operator-only fallback,
  never set up by this repository.

## ADR-025: The mcp command, source, machine-local servers, suspend

Status: accepted, 2026-12-02. Follows setup-dev-mac ADR-060 and extends ADR-019 and ADR-023.
Their rules are unchanged: an entry is an exact command with a pinned version or an exact
https URL, and the policy allows nothing else. Design:
`setup-dev-mac/docs/superpowers/specs/2026-12-02-mcp-catalogue-local-suspend-design.md`.

**Why.** With the policy installed, a Claude Code session loaded only Atlassian and reported the
other servers blocked. The operator needs the public servers and claude.ai connectors allowed
by the narrowest entry, servers that name a private host or a machine path without those values
entering a tracked file, and a way to set the policy aside briefly and put it back.

1. **The catalogue grows to 19 entries, each with a `source`.** `mcp/catalogue.json` stays
   byte for byte setup-dev-mac's. `source` is `user` (the operator registers it), `plugin`,
   `connector` (claude.ai; has a URL) or `project`. The fourth value exists because
   context7's hosted URL (`context7-remote`) is brought by a project's `.mcp.json`, which the
   spec had no word for. Only `user` entries are installed or repinned. `source` is validated
   and never rendered, so the Claude Code file is still byte for byte the Mac's
   `mcp/managed-settings.json` and the Codex file gains one table per command or URL entry.
2. **A machine-local file.** `~/.config/setup-dev-linux-wsl/mcp-local.json` (override
   `AGENT_POLICY_LOCAL`) is a JSON array in the catalogue's shape, `source` optional (means
   `user`). The catalogue's rules apply, except that `http` is allowed for `127.0.0.1`,
   `localhost` or `[::1]` with an explicit numeric port, and a name must not equal a
   catalogue name. It is untracked. It renders to Claude Code's
   `managed-settings.d/50-local.json` and to a `# machine-local` section of Codex's
   `requirements.toml`. Absent or empty: nothing local, and a stale drop-in is moved to its
   backup. Invalid: nothing is installed, exit non-zero, the entry named.
3. **Hardened rules, ported from the Mac's final review.** A URL is parsed, not matched: the
   scheme is literally `http` or `https`, no `@` (userinfo), no `*` anywhere, a port empty or
   all digits. A resolver command (npx, uvx) allows before the package spec only `-y`,
   `--yes`, `-q`, `--quiet` and `--package`/`-p`/`--from` with a pinned value, because
   `--with`, `--registry` and the like let a pinned spec run unpinned code. Whitespace inside
   a spec, or in a `--package`/`--from` value, is refused; a name is matched whole. The local
   file is the one input that widens the allowlist as root, so it must be owned by the
   invoking user and not group- or world-writable, and it is validated and rendered from one
   read. Before the first sudo call of the run, the entries it allows are printed for both
   agents, each with a `diff -u` against what is installed (the drop-in on resume: the
   suspended copy). Every file (`managed-settings.json`, the drop-in, `requirements.toml`) is
   installed as a root-owned `<file>.new` and re-read as root: a regular file, not a symlink,
   root-owned, mode 0644, hashing to the bytes the renderer validated (and printed, for the
   local parts); the drop-in must also be exactly `{"allowedMcpServers": [...]}`. Only when
   all pass is any renamed into place; otherwise every `.new` is removed. Install refuses a
   policy directory that is not root-owned or is group- or world-writable before staging
   anything, and backups are root's and 0644. `--check` fails on any other
   `managed-settings.d/*.json` (each can widen the allowlist or turn
   `allowManagedMcpServersOnly` off), on such a directory, and on an installed file that is a
   symlink, not root-owned or not 0644; `script/verify` runs it with the test overrides
   (`AGENT_POLICY_CATALOGUE`, `_CLAUDE_DIR`, `_CODEX_DIR`, `_ROOT_UID`) unset, and a non-zero
   `AGENT_POLICY_ROOT_UID` is honoured only beside `AGENT_POLICY_CLAUDE_DIR`. The validator
   embedded in `script/agent-policy` is the authority on the rules. `script/lib/mcp_catalogue.py`
   is a lax shape reader for `list`, `versions`, `repin` and `install`; `install`'s safety
   rests on its content check against the INSTALLED policy, not on that reader.
4. **Suspension covers Claude Code only.** `script/mcp policy suspend` moves the managed file
   and the drop-in into `<claude dir>/suspended/` with a UTC stamp; Claude Code then loads any
   server. Codex stays enforced: it is the cheap place to keep a control, and the need was
   Claude Code's connectors. `resume` installs the declared render and the local file as it
   stands, not the moved copies, and removes `suspended/`; a normal apply clears a suspension
   too. While suspended `--check` (so `script/verify`) fails with `Claude Code MCP policy
   SUSPENDED since <time>; run script/mcp policy resume`. There is no timer.
5. **The `script/mcp` command**, with the Mac's words: `list`, `install`, `versions`,
   `repin` and `policy apply|verify|diff|suspend|resume`. `policy` runs `script/agent-policy`
   with the profiles chezmoi has recorded. `install` targets Claude Code when `ai-agents` is
   selected and Codex when `dev` is, and refuses unless each targeted agent's INSTALLED
   policy contains the entry (by content), so it never registers a server Codex would
   disable. `repin` rewrites only the version, in the catalogue and in both golden files
   (`tests/fixtures/agent-policy/*`), runs `tests/agent-policy.sh` and
   `tests/update-report.sh`, restores all three on any failure or interrupt, never commits and
   prints the change to make in setup-dev-mac and setup-dev-win. There is no render step here:
   `agent-policy` renders at apply time, and the golden files stand in for the Mac's.
6. **`update-report` compares against setup-dev-mac's `mcp/catalogue.json`**, whole entries
   (name, source, command or URL), order-insensitive, instead of `managed-settings.json`.
   After a real repin, `tests/agent-policy.sh` compares the catalogue with versions masked,
   so the suite stays green until the Mac repins too; names, sources, commands and URLs stay
   exact.
7. **WSL.** In `dev`, Claude Code follows the Windows policy and its drop-ins
   (`wslInheritsWindowsSettings`), so `/etc/claude-code` is a fallback there. A server used
   only in WSL must also go in setup-dev-win's local file. Whether WSL's Claude Code reads the
   Windows `managed-settings.d` is not documented and is an acceptance item.

Rejected: everything in the catalogue (private hosts and paths in a tracked file, and every
machine allowing every project's servers); dropping `allowManagedMcpServersOnly` so user
settings can add entries (any config file could then widen the policy); suspending Codex too.

## ADR-026: Backup is a runbook

Status: accepted, 2026-12-03.

The `backup` profile (restic, rclone) stays in the default set, as on the Mac (setup-dev-mac
ADR-018); setup-dev-win joins it (its ADR-034). The workflow is a runbook in
`docs/OPERATIONS.md` (Backup), not a script: restic over the `$HOME` state that is not in git
(gnupg, age keys, atuin, kube config), since code lives in git. On WSL the distro's disaster
image is setup-dev-win's `wsl --export`, and the Windows side backs up the Windows profile and
`D:`. Backend credentials stay in rclone's config and the repository password in the password
manager; neither is ever in this repository. Nothing is scheduled; that stays with the operator.

## ADR-027: No local-llm profile; the relay is always installed

Status: accepted, 2026-12-03. Closes W7b.

Spec 8.2 placed `llm-relay` under a `local-llm` profile for the WSL target. Operator decision:
no such profile. socat (`apt/base.list`) and `llm-relay` (`~/.local/bin`, ADR-013, ADR-024)
stay installed on every machine: socat is small, and the relay listens on nothing until the
operator runs it, so a profile would add a catalogue entry, a target rule and a migration for
existing distros while removing nothing that runs. LM Studio itself stays on Windows
(setup-dev-win's `local-llm` profile). On plain Linux the relay is inert: it refuses to start,
saying Windows PowerShell was not found and that it runs inside WSL only.

## ADR-028: Claude Code's MCP allowlist is a soft one

Status: accepted, 2026-12-11, at the operator's explicit request. Follows setup-dev-mac's
ADR-061. Reverses the third rejection in ADR-025 and item 3 of ADR-019 where it says
`allowManagedMcpServersOnly: true`; the entry rules of both are unchanged.

`script/agent-policy` renders `"allowManagedMcpServersOnly": false`, written out. Claude Code
then merges `allowedMcpServers` entries from user, project and local settings into the managed
list (`code.claude.com/docs/en/managed-mcp.md`, read 2026-12-11), so a project allows its own
server from its own `.claude/settings.json` or `.claude/settings.local.json`. The reason is the
Mac's: a project server is an absolute command with the project's path as an argument, and
each one needed a machine-local entry and a `sudo` apply.

Given up: the allowlist is no longer a boundary. Any settings file Claude Code reads can add
an entry, a cloned repository's included, and nothing validates such an entry, so the pinning
rule binds only the catalogue and the local file. ADR-025 rejected this for that reason; the
operator accepts it.

Kept: a server no entry matches still does not load. `serverName` is still refused in the
catalogue and the local file, and does nothing in a project either, because the managed list
has `serverCommand` and `serverUrl` entries and a name match counts only when the list has
none of that kind. `--check` still fails on any other drop-in. The render is again the Mac's,
byte for byte. Codex is unchanged: `requirements.toml` has no such switch and stays strict.

On WSL in `dev`, Claude Code follows the Windows policy, so setup-dev-win's ADR for the same
change is the one that takes effect there. Not verified: that project-scope entries merge as
the page says has been read, not observed.

## ADR-029: Tilt is the Kubernetes inner loop

Status: accepted, 2026-12-17, at the operator's request. Follows setup-dev-mac's ADR-062.

`brew "tilt"` joins `profiles/kubernetes.Brewfile`, so `--target wsl` and `--target linux`
both get it. It comes from homebrew/core, is Apache-2.0, has no Homebrew dependencies, and
has an `x86_64_linux` bottle (formulae.brew.sh, read 2026-12-17). The kubernetes profile
could create, inspect and ship to clusters, but nothing closed the edit, rebuild, redeploy
loop. The Homebrew formula follows the latest stable release, as ADR-011 requires.

Placement: the Linux host. Tilt watches the project tree and drives `docker` and `kubectl`
against the local k3d cluster, so a container would need the Docker socket, the kubeconfig
and a source mount, which the security invariants refuse. The Tiltfile belongs to the
project. Conflicts (ADR-008): none. `docker compose watch` stops at Compose, and Skaffold,
DevSpace and Garden are not installed. The default render goes from 56 to 57 formulae,
under the cap of 70, so this needs no ceiling decision, unlike on the Mac.

Security, from Tilt's source, as recorded in setup-dev-mac ADR-062:

- The UI and port-forwards bind `localhost` by default. On `--target wsl`, setup-dev-win's
  `networkingMode=nat` with `localhostForwarding=true` should make the UI reachable from a
  Windows browser at `http://localhost:10350` without widening the bind. Not observed yet;
  tracked in `TASKS.md`. Do not pass `--host 0.0.0.0` or set `TILT_HOST` to get there.
- Tilt deploys only to contexts it recognises as dev clusters (`k3d-*`, `kind-*` and
  others); any other context fails unless the Tiltfile calls `allow_k8s_contexts`.
- `TILT_DISABLE_ANALYTICS=1` in both shells (ADR-006). Tilt 0.38.0 reports nothing unless
  `TILT_ANALYTICS_URL` is set; the variable pins that, and it overrides a Tiltfile's
  `analytics_settings()`.
- A Tiltfile is code: `local()` runs shell commands, and `load('ext://…')` fetches
  extension code from `github.com/tilt-dev/tilt-extensions` at run time, unpinned unless
  the project passes `ref`. Nothing in this repository runs `tilt up`.
