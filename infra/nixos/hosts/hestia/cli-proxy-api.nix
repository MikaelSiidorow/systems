{
  config,
  pkgs,
  inputs,
  ...
}:
let
  claudeCode = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code;
  release = "v8.1.35";
  cliProxyApi = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "cli-proxy-api";
    version = pkgs.lib.removePrefix "v" release;
    src = pkgs.fetchurl {
      url = "https://github.com/router-for-me/CLIProxyAPI/releases/download/${release}/CLIProxyAPI_${version}_linux_amd64_no-plugin.tar.gz";
      sha256 = "914dc534a929a1c23d0886a963a41cfd25b46daf4540ffeb65879dcfc7d2773e";
    };
    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;
    installPhase = ''
      install -Dm755 cli-proxy-api "$out/bin/cli-proxy-api"
    '';
  };
  configTemplate = pkgs.writeText "cli-proxy-api.yaml" ''
    config-version: 8
    server:
      host: "127.0.0.1"
      port: 8317
    access:
      api-keys: []
    management:
      # Tailnet management works through Caddy's loopback upstream.
      allow-remote: false
      secret-key: "@MANAGEMENT_KEY@"
      disable-auto-update-panel: true
    # One Codex account: a cached quota cooldown has no failover target and
    # outlives manual quota resets (upstream #5639), so let OpenAI answer.
    routing:
      retry:
        request-retry: 0
      cooldown:
        disable-cooling: true
    oauth:
      auth-dir: "/var/lib/cli-proxy-api/auth"
    # The proxy reports its own pinned Claude Code version for clients it
    # doesn't recognise (T3 Code), and the API rejects newer models for old
    # versions. Report the version we actually run.
    claude-header-defaults:
      user-agent: "claude-cli/${claudeCode.version} (external, cli)"
    observability:
      logs:
        request-log: false
  '';
in
{
  environment.systemPackages = [ cliProxyApi ];

  # Headscale owns this stable address and hestia.vpn.miksu.app DNS name.
  security.acme.certs."hestia.vpn.miksu.app" = {
    dnsProvider = "cloudflare";
    dnsResolver = "1.1.1.1:53";
    credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.cloudflare-dns-api-token.path;
  };
  services.caddy.virtualHosts."https://hestia.vpn.miksu.app:8317" = {
    useACMEHost = "hestia.vpn.miksu.app";
    extraConfig = ''
      bind 100.64.0.3
      # Bridge short CLIProxyAPI restarts. Keep Caddy's default retry
      # policy so POSTs are only retried on connection failures.
      reverse_proxy 127.0.0.1:8317 {
        lb_try_duration 6s
      }
    '';
  };
  # The dashboard's name, also Headscale's (olympus/headscale.nix). API
  # clients keep the address above. 443 is open on tailscale0 already
  # (reverse-proxy.nix).
  security.acme.certs."cliproxy.miksu.app" = {
    dnsProvider = "cloudflare";
    dnsResolver = "1.1.1.1:53";
    credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.cloudflare-dns-api-token.path;
  };
  services.caddy.virtualHosts."https://cliproxy.miksu.app" = {
    useACMEHost = "cliproxy.miksu.app";
    extraConfig = ''
      bind 100.64.0.3
      reverse_proxy 127.0.0.1:8317
    '';
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 8317 ];

  users.groups.cli-proxy-api = { };
  users.users.cli-proxy-api = {
    isSystemUser = true;
    group = "cli-proxy-api";
    home = "/var/lib/cli-proxy-api";
  };

  # Caddy exposes the loopback backend only on Hestia's tailnet address.
  systemd.services.cli-proxy-api = {
    description = "CLIProxyAPI subscription gateway";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    restartTriggers = [ configTemplate ];
    preStart = ''
      set +x
      mkdir -p auth
      if [ ! -s management-key ]; then
        ${pkgs.openssl}/bin/openssl rand -hex 32 > management-key
      fi
      ${pkgs.gnused}/bin/sed "s/@MANAGEMENT_KEY@/$(cat management-key)/" ${configTemplate} > config.yaml
      # Custom sources never fall back to upstream, so use them only once
      # cli-proxy-api-catalog.nix has written both.
      catalog=/var/lib/cli-proxy-api-catalog
      if [ -s $catalog/models.json ] && [ -s $catalog/codex_client_models.json ]; then
        printf 'models:\n  catalog: "%s"\n  codex-catalog: "%s"\n' \
          $catalog/models.json $catalog/codex_client_models.json >> config.yaml
      fi
    '';
    serviceConfig = {
      User = "cli-proxy-api";
      Group = "cli-proxy-api";
      StateDirectory = "cli-proxy-api";
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/cli-proxy-api";
      UMask = "0077";
      ExecStart = "${cliProxyApi}/bin/cli-proxy-api -config /var/lib/cli-proxy-api/config.yaml";
      Restart = "on-failure";
      RestartSec = 5;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
    };
  };
}
