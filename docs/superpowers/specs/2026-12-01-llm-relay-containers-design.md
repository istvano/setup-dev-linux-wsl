# llm-relay for containers — design (short)

Date: 2026-12-01. Repository: setup-dev-linux-wsl. Part of W7 (the LM Studio half; backup is
designed separately). Approved by the operator in conversation on 2026-12-01.

## Why

The operator runs LM Studio on Windows and develops in WSL. Docker containers in WSL must be
able to call LM Studio's API.

`llm-relay` (ADR-013) already bridges WSL to LM Studio:
- `socat` listens on WSL `127.0.0.1:1234`;
- each connection starts the inbox Windows PowerShell through interop, which connects to
  Windows `localhost:1234`.

It was tested on the acceptance machine on 2026-11-26. A container has its own loopback, so
it cannot reach WSL's `127.0.0.1`. Containers and k3d pods reach the WSL host through their
Docker bridge gateway instead.

## Approaches

- **A. `llm-relay` also listens on the Docker bridge gateways (chosen).**
  - Same `--pump` path, nothing new on Windows.
  - The gateway addresses exist only inside the WSL VM; NAT keeps them off Windows and the
    LAN.
  - Cost: every container on those bridges can reach LM Studio. That is the point, and
    `--loopback-only` keeps the old behaviour.
- **B. LM Studio "Serve on Local Network" plus a Windows Firewall rule scoped to WSL.**
  - No relay.
  - LM Studio would listen on every Windows interface, and a firewall rule would be the only
    thing keeping it off the LAN.
  - It is the fallback only if A fails, and choosing it is the operator's decision.
- **Rejected:**
  - mirrored networking, `netsh portproxy` and `0.0.0.0` binds (ADR-013, spec 8.2);
  - a systemd service: the operator keeps llm-relay on demand.

## Design

1. **Listen addresses.**
   - `127.0.0.1` as today.
   - Plus the IPv4 gateway of the Docker network `bridge`.
   - Plus the IPv4 gateway of the substrate network. Its name comes from `SUBSTRATE_NETWORK`,
     else the `SUBSTRATE_NETWORK=` line of
     `${XDG_CONFIG_HOME:-~/.config}/setup-dev-linux-wsl/substrate.env` (parsed, never
     sourced), else `k3d-lan`.
   - Gateways come from `docker network inspect`.
2. **Fail closed on addresses.**
   - A gateway is used only if it is a dotted-quad IPv4 inside 10.0.0.0/8, 172.16.0.0/12 or
     192.168.0.0/16.
   - Anything else is skipped with a warning naming it.
   - `0.0.0.0` and an empty value are never used.
   - The same address is never bound twice.
3. **Missing networks.**
   - A network that does not exist is skipped.
   - When Docker is absent, not running or not accessible to the user, it is skipped too.
     The relay then serves loopback only and prints one line saying containers cannot reach
     it, and why.
4. **One `socat` per address,** each `TCP-LISTEN:<port>,bind=<addr>,reuseaddr,fork`
   `EXEC:"<self> --pump <port>"`.
   - The script waits on all of them.
   - Ctrl+C, or any one exiting, stops them all.
   - It exits non-zero if one failed.
   - The existing "port already in use" check stays and covers every address.
5. **Output.** On start, one line per address: loopback, then
   `containers: http://<addr>:<port>/v1 (<network>)`. Then a line with how a container
   calls it:
   - `--add-host=host.docker.internal:host-gateway`, then `http://host.docker.internal:<port>/v1`;
   - on the substrate network and from k3d pods: `http://<gateway>:<port>/v1`, which k3d
     names `host.k3d.internal`.
6. **`--loopback-only`** restores today's behaviour.
7. **`--check`** keeps its Windows-side test. While a relay is running, it also sends
   `GET /v1/models` through each gateway address it finds listening, using curl from
   `apt/base.list`. It prints the HTTP status per address, or says no relay is listening
   there. This proves the gateway listeners without pulling a container image. The real
   container call is the operator's acceptance step.
8. **Unchanged:**
   - on demand;
   - the port rule (digits, 1-65535);
   - the Windows half;
   - "Serve on Local Network" off;
   - no `0.0.0.0` listener.

## Non-goals

- A systemd unit.
- Picking up a network created after the relay started: restart the relay.
- IPv6 gateways.
- Changing LM Studio or Windows.

## Acceptance (operator)

With LM Studio serving and `llm-relay` running, each of these lists the loaded models:
- `docker run --rm --add-host=host.docker.internal:host-gateway curlimages/curl:8.11.1 -s http://host.docker.internal:1234/v1/models`
- the same with `--network k3d-lan` and `http://<k3d-lan gateway>:1234/v1/models`

Also, one streamed chat completion from a container arrives token by token.

## Left to the builder

- The exact output wording, within point 5.
- How the gateway discovery is factored inside the single script. It stays one file, managed
  by chezmoi.
