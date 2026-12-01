# llm-relay for containers — design (short)

Date: 2026-12-01. Repository: setup-dev-linux-wsl. Part of W7 (the LM Studio half; backup is
designed separately). Approved by the operator in conversation on 2026-12-01; trimmed to the
minimum at the operator's request the same day.

## Why

The operator runs LM Studio on Windows and develops in WSL. Docker containers and k3d pods in
WSL must call LM Studio's API through `host.docker.internal` (Docker) or `host.k3d.internal`
(k3d).

`llm-relay` (ADR-013) already bridges WSL `127.0.0.1:1234` to LM Studio through interop. A
container has its own loopback, so it cannot reach WSL's `127.0.0.1`. Those two names resolve
to Docker bridge gateway addresses instead:
- `host.docker.internal`, with `--add-host=host.docker.internal:host-gateway`, resolves to
  the default bridge gateway, normally `172.17.0.1`;
- `host.k3d.internal` resolves to the gateway of the cluster's network, `k3d-lan`, normally
  `172.30.0.1`.

## Approaches

- **A. `llm-relay` also listens on those two gateway addresses (chosen).** It uses the
  existing socat and `--pump` path, so nothing new runs on Windows. The addresses exist only
  inside the WSL VM.
- **B. `docker run --network host`.** No change at all. Rejected, because it is not
  available to k3d pods, and because the container's own `0.0.0.0` ports become visible to
  Windows.
- **C. LM Studio "Serve on Local Network" plus a Windows Firewall rule.** This is the
  operator-only fallback.

## Design (the minimum)

1. **Listen addresses.** `serve` binds `127.0.0.1` as today. It also binds the IPv4 gateway
   of the Docker network `bridge` and of the network `${SUBSTRATE_NETWORK:-k3d-lan}`, each
   read with
   `docker network inspect <name> -f '{{range .IPAM.Config}}{{.Gateway}} {{end}}'`.
2. **When a gateway is skipped.**
   - A network that does not exist is skipped. So is every gateway when docker is
     unavailable; the relay then serves loopback only.
   - A gateway that is not a private IPv4 address (10/8, 172.16/12, 192.168/16) is skipped
     with a warning, so `0.0.0.0` or anything public can never be bound.
   - A duplicate address is bound once.
3. **One socat per address,** with the same options as today:
   `TCP-LISTEN:<port>,bind=<addr>,reuseaddr,fork EXEC:"<self> --pump <port>"`. Ctrl+C stops
   all of them. If any one exits, the rest are stopped and the relay exits non-zero.
4. **Start-up output.** One line per address. Then a line naming
   `host.docker.internal` (with `--add-host=host.docker.internal:host-gateway`) and
   `host.k3d.internal`, followed by `:<port>/v1`.

Unchanged: on demand, `--check`, the port rule, the Windows half, "Serve on Local Network"
off, no `0.0.0.0`.

## Non-goals

- A systemd unit, IPv6, or a `--check` for containers.
- Picking up a network created after start: restart the relay.

## Acceptance (operator)

With LM Studio serving and `llm-relay` running, each of these lists the loaded models:
- `docker run --rm --add-host=host.docker.internal:host-gateway curlimages/curl:8.11.1 -s http://host.docker.internal:1234/v1/models`
- a pod in a k3d cluster on `k3d-lan`, calling `curl -s http://host.k3d.internal:1234/v1/models`
