# Systems

Configuration for my machines, servers and the services on them: workstations, coding agents, a small K3s cluster on Hetzner, a home server and the home network. Each flake has its own `flake.lock`.

Run `nix develop` at the repository root or use direnv. The [development shell](flake.nix) needs only public nixpkgs. The deployment flakes stay in their own directories.

```sh
python3 -B infra/nixos/hosts/hestia/test_ops_metrics.py
make k8s-check
```

## Workstations and agents

- [`workstations/`](workstations/README.md): nix-darwin for the work Mac and NixOS for the [Framework Laptop 13 Pro](workstations/hosts/framework/README.md). Both use Home Manager and switch manually. The Mac runs a local CLIProxyAPI pool for its work Claude seats.
- [`modules/home/core/`](modules/home/core/): shared shell (zsh, direnv, nix-index) and CLI tools.
- [`modules/home/agents/`](modules/home/agents/README.md): Claude Code, Codex and Antigravity setup. It installs the CLIs, my global `AGENTS.md`, settings baselines that merge into the local config, and a set of skills for taking work from a ticket to a merged PR.

## Infrastructure

- [`infra/`](infra/): NixOS flake for the Hetzner K3s host (`olympus`) and [Hestia](infra/nixos/hosts/hestia/README.md), the home server running Home Assistant and the Tailscale subnet router, and [phobos](infra/nixos/hosts/phobos/README.md), NixOS in WSL2 on the gaming PC. Host secrets are SOPS-encrypted.
- [`k8s/`](k8s/): manifests synced from Git — Flux (`k8s/clusters/olympus/`) manages the Flux Operator status UI (`k8s/flux-ui/`), Gatus (`k8s/gatus/`), [game proxy](k8s/game/), Katalyst (`k8s/clusters/olympus/katalyst.yaml`), Refinery (`k8s/refinery/`), [wger](docs/wger.md) (`k8s/wger/`, `k8s/wger-ingress/`), Headscale's Service and ingress (`k8s/headscale/`), the [observability stack](docs/observability.md) (`k8s/monitoring/`) and the shared infrastructure layers (`k8s/infrastructure/`: Traefik and cert-manager, then the ClusterIssuers and their DNS token).
- [`tofu/`](tofu/): OpenTofu for the Hetzner server and Cloudflare DNS; cluster secrets live in Git as SOPS files under `k8s/`.
- [`openwrt/`](openwrt/): firmware builds and UCI config for the [Cerberus router](openwrt/r6220/README.md) and the [Hermes access point](openwrt/archer-c6-v2/README.md).
- [`mobile/`](mobile/README.md): Nix-on-Droid flake for Iris (OnePlus Nord 4 running LineageOS 24).
- [`windows/`](windows/): `winget configure` setup for [ares](windows/ares/README.md), the Windows gaming PC.

The tailnet and network layout are in [docs/headscale-network-diagram.md](docs/headscale-network-diagram.md).

## Deploying

Pushing to `main` deploys whatever changed: OpenTofu, then NixOS (built in CI, switched on olympus). Flux syncs `k8s/` automatically and a smoke job checks the rollout. Hestia and the routers are deployed by hand.

- [docs/deploying.md](docs/deploying.md): pipeline order, manual deploys, setting up a new server, kubectl access and secrets.
- [docs/dependencies.md](docs/dependencies.md): Renovate and flake-lock PRs, what merges itself and how to verify each merge.

## License

MIT, see [LICENSE](LICENSE), unless a directory has its own LICENSE file.
