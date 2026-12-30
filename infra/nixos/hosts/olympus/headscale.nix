{ config, pkgs, ... }:
let
  headscalePolicy = pkgs.writeText "headscale-policy.json" (
    builtins.toJSON {
      # Personal devices remain user-owned. Infrastructure nodes are converted
      # to tag ownership only after this policy has been deployed successfully.
      tagOwners = {
        "tag:infra" = [ "mikael@" ];
        "tag:home-subnet-router" = [ "mikael@" ];
        "tag:compute" = [ "mikael@" ];
        "tag:ci" = [ "mikael@" ];
        "tag:ci-deploy" = [ "mikael@" ];
        "tag:telemetry-reader" = [ "mikael@" ];
      };

      autoApprovers.routes."192.168.67.0/24" = [ "tag:home-subnet-router" ];

      acls = [
        {
          action = "accept";
          src = [ "mikael@" ];
          dst = [
            "mikael@:*"
            "tag:infra:*"
            "tag:home-subnet-router:*"
            "tag:compute:*"
            "192.168.67.0/24:*"
          ];
        }
        {
          # Elsa's phone only needs Home Assistant (ha.miksu.app via Hestia).
          action = "accept";
          src = [ "elsa@" ];
          dst = [ "192.168.67.170:443" ];
        }
        {
          # Hestia and compute hosts ship host metrics and logs to the cluster Alloy (OTLP/HTTP).
          action = "accept";
          src = [
            "tag:home-subnet-router"
            "tag:compute"
          ];
          dst = [ "tag:infra:4318" ];
        }
        {
          # Hestia is a single tailnet node; allow it to reach tailnet-only
          # HTTPS services on olympus (Katalyst, Grafana, Flux UI).
          action = "accept";
          src = [ "tag:home-subnet-router" ];
          dst = [ "tag:infra:443" ];
        }
        {
          # Agents on Hestia read their own telemetry through Grafana.
          action = "accept";
          src = [ "tag:telemetry-reader" ];
          dst = [ "tag:infra:443" ];
        }
        {
          # Hestia uses SSH and the native Windows T3 environment on ares.
          action = "accept";
          src = [ "tag:home-subnet-router" ];
          dst = [
            "100.64.0.27:22"
            "100.64.0.27:3776"
          ];
        }
        {
          # Only Olympus needs the room web server. Personal devices already
          # reach the gameplay port on Ares directly via the mikael@ rule.
          action = "accept";
          proto = "tcp";
          src = [ "100.64.0.1" ];
          dst = [ "100.64.0.27:18080" ];
        }
        {
          # olympus sends its nightly restic backups to Hestia's rest-server.
          action = "accept";
          src = [ "tag:infra" ];
          dst = [ "tag:home-subnet-router:8000" ];
        }
        {
          # The deploy smoke test checks the tailnet-only Ingress hosts.
          action = "accept";
          src = [ "tag:ci" ];
          dst = [ "tag:infra:443" ];
        }
        {
          # k8s-rollout.yml restarts app deployments through the k3s API.
          action = "accept";
          src = [ "tag:ci-deploy" ];
          dst = [ "tag:infra:6443" ];
        }
      ];
    }
  );
in
{
  services.headscale = {
    enable = true;
    address = "0.0.0.0"; # Needs to be reachable from K8s CNI bridge (10.42.0.1); Hetzner firewall blocks 8080 externally
    port = 8080;
    settings = {
      server_url = "https://hs.miksu.app";
      dns = {
        magic_dns = true;
        base_domain = "vpn.miksu.app";
        override_local_dns = true;
        nameservers.global = [
          "https://dns.quad9.net/dns-query"
        ];
        nameservers.split."home.arpa" = [
          "192.168.67.1"
        ];
        extra_records = [
          {
            name = "flux.miksu.app";
            type = "A";
            value = "100.64.0.1";
          }
          {
            name = "game.miksu.app";
            type = "A";
            value = "100.64.0.1";
          }
          {
            name = "grafana.miksu.app";
            type = "A";
            value = "100.64.0.1";
          }
          {
            # Personal Katalyst Cell, tailnet-only via olympus's Traefik (k8s/katalyst/).
            name = "katalyst.miksu.app";
            type = "A";
            value = "100.64.0.1";
          }
          {
            name = "ha.miksu.app";
            type = "A";
            value = "192.168.67.170";
          }
          {
            # phobos's T3, served by Hestia's Caddy (hestia/phobos-t3.nix).
            name = "phobos.vpn.miksu.app";
            type = "A";
            value = "100.64.0.3";
          }
          {
            # Saha, served by Hestia's Caddy (hestia/saha-service.nix).
            name = "saha.miksu.app";
            type = "A";
            value = "100.64.0.3";
          }
          {
            # CLIProxyAPI's dashboard on Hestia (hestia/cli-proxy-api.nix).
            name = "cliproxy.miksu.app";
            type = "A";
            value = "100.64.0.3";
          }
        ];
      };
      prefixes = {
        v4 = "100.64.0.0/10";
        v6 = "fd7a:115c:a1e0::/48";
      };
      policy = {
        mode = "file";
        path = headscalePolicy;
      };
      derp.server = {
        enabled = true;
        region_id = 999;
        region_code = "headscale";
        region_name = "Headscale Embedded DERP";
        stun_listen_addr = "0.0.0.0:3478";
      };
    };
  };

  services.tailscale = {
    enable = true;
    # Pods behind the tailnet-only allowlists must see tailnet addresses.
    extraSetFlags = [ "--snat-subnet-routes=false" ];
  };

  # NixOS rollbacks do not roll back Headscale's database migrations. Keep a
  # stopped, version-specific snapshot before the newly selected binary starts.
  systemd.services.headscale.preStart = ''
    backup_dir=/var/lib/headscale/upgrade-backups/pre-${config.services.headscale.package.version}

    if [[ ! -e "$backup_dir/.complete" && -e /var/lib/headscale/db.sqlite ]]; then
      mkdir -p "$backup_dir"
      for file in \
        /var/lib/headscale/db.sqlite \
        /var/lib/headscale/db.sqlite-wal \
        /var/lib/headscale/db.sqlite-shm \
        /var/lib/headscale/*.key
      do
        [[ ! -e "$file" ]] || cp -a "$file" "$backup_dir/"
      done
      touch "$backup_dir/.complete"
    fi
  '';

  networking.firewall = {
    trustedInterfaces = [ "tailscale0" ];
    allowedUDPPorts = [ 3478 ];
    checkReversePath = "loose";
  };

  environment.systemPackages = [ config.services.headscale.package ];
}
