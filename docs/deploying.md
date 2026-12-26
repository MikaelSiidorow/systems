# Deploying

Operational reference: how changes reach each machine, first-time setup, cluster access and secrets.

## Architecture

```
NixOS (k3s.nix)
  |
  |-- Flux Operator + FluxInstance (GitOps)
  |-- flux-system/sops-age (olympus's age key, for SOPS)
  |
  v
Flux (k8s/clusters/olympus/) syncs from git
  |
  |-- k8s/infrastructure/controllers: Traefik (ingress), cert-manager (TLS)
  |-- k8s/infrastructure/configs: ClusterIssuers
  |-- k8s/refinery, k8s/wger, k8s/monitoring, k8s/gatus, ...
  |-- decrypts k8s/**/*.sops.yaml Secrets with olympus's age key
```

**Separation of concerns:**

- **OpenTofu** (`tofu/`) provisions cloud infrastructure (Hetzner server, Cloudflare DNS)
- **NixOS** (`infra/nixos/`) manages the Hetzner cluster host and the Hestia home server
- **OpenWrt** (`openwrt/`, own flake and lock) manages the Cerberus router and Hermes access point
- **Flux** syncs application manifests and SOPS-encrypted Secrets from `k8s/` and pinned Git sources to the cluster

## Structure

```
systems/
├── tofu/                    # Cloud resources (Hetzner, Cloudflare)
├── workstations/            # nix-darwin + home-manager flake (own flake.lock)
├── modules/home/            # Shared home-manager modules: core (shell, CLI tools), agents
├── openwrt/                 # Router firmware + UCI config flake (own flake.lock, updated daily)
├── infra/                   # NixOS flake: Hestia, Olympus (own flake.lock)
│   ├── nixos/hosts/
│   │   ├── olympus/         # Hetzner K3s and public infrastructure
│   │   └── hestia/          # Home Assistant and home-network services
│   └── secrets/             # SOPS-encrypted host secrets
├── k8s/
│   ├── clusters/olympus/    # Flux Kustomizations: what Flux syncs, in which order
│   ├── refinery/            # Refinery K8s manifests
│   ├── wger/                # wger workout manager manifests
│   ├── wger-ingress/        # wger public Ingress, applied after its bootstrap Job
│   ├── monitoring/          # Observability HelmReleases
│   ├── gatus/               # Status page
│   ├── infrastructure/      # Shared controllers (Traefik, cert-manager), then their config (ClusterIssuers)
│   ├── flux-ui/             # Flux Operator status page (tailnet only)
│   └── headscale/           # Headscale Service (host) and ingress
├── docs/                    # Architecture & observability docs
├── bin/                     # Utility scripts (ssh)
└── .github/workflows/
    ├── ci.yml               # PR entry point; CI Summary is the only required check
    ├── workstations.yml     # Workstation flake checks and builds
    ├── deploy.yml           # Infra checks on PRs, deploys on push to main
    ├── update-flake-lock.yml # Lock update PRs per flake
    ├── hirsi.yml            # Hirsi main into Saha, then Saha into infra
    ├── renovate.yml         # Renovate (config in renovate.json), as mikael-systems-bot
    └── k8s-rollout.yml      # K8s rollout restart (reusable)
```

## Pipeline

Push to `main` triggers deploys automatically based on changed paths. Manual deploys via workflow dispatch (select component: `tofu`, `nixos`, or `all`).

### Deploy pipeline ordering

```
tofu  →  nixos  →  smoke
(infra)  (OS)       ↑
                 Flux syncs k8s/ from git
                 (apps and their Secrets)
```

1. **`tofu`** — creates/updates cloud resources (server, DNS)
2. **`nixos`** — builds the olympus NixOS config in CI, copies it to olympus and switches to it (installs K3s, the Flux Operator, etc.). olympus never builds its own system: it has too little memory. A run on main that waited behind a newer one skips if olympus runs that newer commit as its deploy switched it, and fails otherwise; the host keeps its records in `/var/lib/nixos-deploy`. If main is ever force-pushed, let queued deploys finish, then delete that directory.
3. **Flux** — automatically syncs `k8s/clusters/olympus/` and everything it references (no CI needed)
4. **`smoke`** — waits for Flux to apply the commit (every Kustomization and HelmRelease Ready, every Secret decrypted) and the workloads to roll out, then checks that no container restarts and every Ingress host answers (`.github/scripts/smoke.sh`)

K8s manifest changes are deployed by Flux within a few minutes of pushing to `main`; the deploy workflow runs only the smoke job for these.

Hestia is deployed independently from a machine that can resolve and reach
`hestia.home.arpa`. Deployment uses the normal user and prompts for sudo:

```bash
nix run ./infra#deploy -- -s ./infra#hestia
```

`-s` skips `nix flake check`, which builds every node's system (deploy-rs's
checks reference them all), not just the target. CI already builds them on each
infra PR, and the deploy still builds the target.

The existing CI NixOS job continues to deploy only `olympus`; Hestia being
offline does not block Hetzner deployments.

Router firmware and deployment outputs are built on x86_64 Linux. Deployments
run persistently through Hestia so they continue if the router briefly drops
the caller's network connection:

```bash
make build-router-firmware
make deploy-cerberus
make deploy-hermes
```

The active Refinery base still references `:production` for the app and Zero.
Refinery disabled automatic promotion ahead of the Hirsi migration. Keep
those tags frozen. The app runs migrations on startup.

[Refinery Hirsi cutover](refinery-hirsi.md) covers the inactive overlay, its PostgreSQL prerequisites, the maintenance window and rollback.

### Initial setup (new server)

1. Provision server with OpenTofu:

   ```bash
   make tf-init tf-apply
   cd tofu && sops exec-env ../infra/secrets/ci.yaml 'tofu output k3s_ipv4_address'
   ```

2. Update `infra/flake.nix` with the new IP.

3. Install NixOS via nixos-anywhere:

   ```bash
   nix run github:nix-community/nixos-anywhere -- \
     --flake ./infra#olympus --target-host root@<IP>
   ```

4. The new server makes a new age key, so Flux can't decrypt the Secrets yet. Read its public key with `ssh root@<IP> age-keygen -y /var/lib/sops-nix/key.txt`, put it into `.sops.yaml` as `&olympus`, run `sops updatekeys` on `infra/secrets/olympus.yaml` and every `k8s/**/*.sops.yaml`. Before pushing, update the host recipient in each pinned source that uses SOPS, run `sops updatekeys` on its encrypted Secrets and merge there first. Review each source diff and advance the corresponding `GitRepository` commit pins here in the same change as the local key updates.

5. Verify Flux synced the apps:
   ```bash
   ssh root@<IP> "kubectl -n flux-system get kustomizations,helmreleases"
   ```

### Local kubectl access

The K3s API (port 6443) is not exposed to the internet. Use an SSH tunnel:

```bash
ssh -L 6443:127.0.0.1:6443 root@$(sops exec-env infra/secrets/ci.yaml 'tofu -chdir=tofu output -raw k3s_ipv4_address')
```

Then in another terminal (the node is still called `k8s-server`: local-path volumes are pinned to the node name, so k3s keeps it through `--node-name`):

```bash
# Fetch kubeconfig (one-time)
ssh root@<IP> cat /etc/rancher/k3s/k3s.yaml > ~/.kube/k3s-config

# Use it
KUBECONFIG=~/.kube/k3s-config kubectl get pods -n refinery
```

## Secrets

- **`infra/secrets/ci.yaml`** (SOPS): secrets that CI and you both need, one environment variable per key: the OpenTofu state passphrase, the provider tokens (`HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN`, `SCW_SECRET_KEY`) and the R2 state credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`). Values must be single-line and free of `%`. Encrypted to your post-quantum age key and to CI's, whose private half is the `SOPS_AGE_KEY` Actions secret. `.github/scripts/ci-secrets.sh` loads it into a job. Edit with `sops infra/secrets/ci.yaml`.
- **`infra/secrets/olympus.yaml`** (SOPS): secrets olympus itself needs: the passwords of the `refinery`, `zero` and `wger` database roles, and the restic repository password and rest-server login for its backups (`docs/adr/0003-backups-with-restic.md`). sops-nix decrypts it on the host and a unit sets the role passwords whenever the file changes. Encrypted to your post-quantum age key and to olympus's. The cluster's Secrets carry the same passwords (`k8s/refinery/refinery-secrets.sops.yaml` for `refinery` and `zero`, `k8s/wger/wger-secrets.sops.yaml` for `wger`), so rotating one means changing both places.
- **olympus's age key**: olympus makes its own post-quantum age key at `/var/lib/sops-nix/key.txt` the first time it boots without one, for sops-nix and Flux (`flux-sops-age.service` and `flux-sops-age.path` sync it into `flux-system/sops-age` at boot and whenever the file changes). The key stays on olympus, though the `flux-system/sops-age` copy is readable by cluster-admin controllers; give Flux a separate age key if `olympus.yaml` ever holds host-only secrets that cluster workloads should not share. The NixOS deploy job prints the public key as `SOPS recipient:`. For a replacement server, follow [initial setup](#initial-setup-new-server) to update the recipients here and in pinned sources.
- **GitHub Actions secrets**: `SOPS_AGE_KEY`, SSH keys, the GitHub App and the Headscale auth key. The `REFINERY_*`, `WGER_*`, `GRAFANA_ADMIN_PASSWORD`, `TELEGRAM_BOT_TOKEN` and `BRAWL_STARS_API_KEY` ones are unused since the apps moved to Flux and can be deleted.
- **GitHub Actions variables**: `K3S_HOST`
- **olympus's SSH host key**: pinned as `K3S_HOST_KEY` in `.github/workflows/deploy.yml`, so the deploy jobs refuse any other server at that address. A rebuilt server has a new one: replace it with the output of `ssh root@<IP> cat /etc/ssh/ssh_host_ed25519_key.pub`, without the trailing comment.
- **K8s secrets**: SOPS-encrypted `k8s/**/*.sops.yaml` manifests, encrypted to your post-quantum age key and olympus's and decrypted by Flux. Edit one with `sops <file>`; Flux applies the change, and Deployments that read the Secret as environment variables need a `kubectl rollout restart` to pick it up (rotating the shared Telegram bot token updates `k8s/gatus/gatus-telegram-token.sops.yaml` and `k8s/monitoring/alertmanager-telegram-token.sops.yaml`, followed by a `gatus` rollout; the Cloudflare token lives in both `infra/secrets/ci.yaml` and `k8s/infrastructure/configs/cloudflare-api-token.sops.yaml`). `k8s/**/secrets.yaml` is gitignored.

## OpenTofu state

The `tofu/` root keeps its state in the `terraform-state` R2 bucket, encrypted with `TF_VAR_state_passphrase` from `infra/secrets/ci.yaml`. Every `tofu` command that touches state needs it, so run them through SOPS: the `make tf-*` targets do, and anything else goes inside `sops exec-env infra/secrets/ci.yaml '<command>'`. Losing the passphrase loses the state, so it lives only in that file, which your age key (backed up in Bitwarden) decrypts.

A run that dies mid-apply can leave its lock behind, and later runs then wait ten minutes and fail with `Error acquiring the state lock`. Check that no deploy is running, then release it with the lock ID from that error:

```bash
cd tofu
sops exec-env "$(git rev-parse --show-toplevel)/infra/secrets/ci.yaml" 'tofu force-unlock <lock-id>'
```
