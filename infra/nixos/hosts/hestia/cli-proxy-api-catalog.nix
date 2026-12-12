# CLIProxyAPI only routes and lists models in its catalogs, which
# router-for-me/models maintains by hand, so a new OpenAI model can stay
# unusable through the proxy for days after Codex serves it. This adds the
# Codex models OpenAI lists for our account (`codex debug models`, with the
# direct login in ~/.codex) to the upstream catalogs, cloning each from the
# upstream model of the same family (astra, sol). Once upstream lists a model,
# its own entry wins and nothing is added.
{
  pkgs,
  username,
  ...
}:
let
  dir = "/var/lib/cli-proxy-api-catalog";
  codex = import ../../../../modules/codex-native.nix { inherit pkgs; };
  # The client catalog Codex gets from the proxy: OpenAI's entry over the
  # upstream entry of the same family, so fields only upstream has stay.
  codexFilter = pkgs.writeText "codex-catalog.jq" ''
    def family: split("-") | last;
    .models as $up
    | ($up | map(.slug)) as $have
    | .models += [
        $live[0].models[]
        | select(.visibility == "list" and (.slug as $s | $have | index($s) | not))
        | . as $m
        | (first($up[] | select((.slug | family) == ($m.slug | family))) // $up[0]) * $m
      ]
  '';
  # The routing catalog: listed client models that no codex-* plan section
  # routes yet, cloned from the same-family entry in each section that has
  # one. Upstream updates its two catalogs separately, in either order, and
  # a model it routes anywhere keeps upstream's choice of plans.
  routingFilter = pkgs.writeText "routing-catalog.jq" ''
    def family: split("-") | last;
    [ to_entries[] | select(.key | startswith("codex-")) | .value[].id ] as $routed
    | [ $codex[0].models[]
        | select(.visibility == "list" and (.slug as $s | $routed | index($s) | not)) ] as $new
    | with_entries(
        if (.key | startswith("codex-")) then
          .value as $section
          | .value += [
              $new[] | . as $m
              | first($section[] | select((.id | family) == ($m.slug | family)))
              | .id = $m.slug
              | .display_name = $m.display_name
              | .version = ($m.slug | sub("-[^-]*$"; ""))
              | .description = ($m.description // .description)
              | .context_length = ($m.context_window // .context_length)
              | .thinking.levels = [ $m.supported_reasoning_levels[]?.effort ]
              | if $m.supports_search_tool == true then .native_capabilities.web_search = true
                else del(.native_capabilities) end
            ]
        else . end
      )
  '';
  update = pkgs.writeShellApplication {
    name = "cli-proxy-api-catalog";
    runtimeInputs = [
      codex
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      base=https://raw.githubusercontent.com/router-for-me/models/refs/heads/main
      curl -fsS --max-time 60 "$base/models.json" -o "$tmp/up-models.json"
      curl -fsS --max-time 60 "$base/codex_client_models.json" -o "$tmp/up-codex.json"
      # These files replace upstream's for every provider, so a broken Codex
      # login must not hold back upstream's updates: keep the models the last
      # run added, publish, and fail afterwards so it shows.
      live_failed=
      if ! { codex debug models > "$tmp/live.json" &&
        jq -e '.models | length > 0' "$tmp/live.json" > /dev/null; }; then
        live_failed=1
        echo "codex debug models failed; keeping the models the last run added" >&2
        if [ -s "${dir}/codex_client_models.json" ]; then
          cp "${dir}/codex_client_models.json" "$tmp/live.json"
        else
          echo '{"models": []}' > "$tmp/live.json"
        fi
      fi

      jq --slurpfile live "$tmp/live.json" -f ${codexFilter} \
        "$tmp/up-codex.json" > "$tmp/codex_client_models.json"
      jq --slurpfile codex "$tmp/codex_client_models.json" -f ${routingFilter} \
        "$tmp/up-models.json" > "$tmp/models.json"

      jq -r --slurpfile up "$tmp/up-codex.json" \
        '($up[0].models | map(.slug)) as $u | .models[].slug | select(. as $s | $u | index($s) | not) | "adding " + .' \
        "$tmp/codex_client_models.json"
      # Rename into place, so the proxy never reads a half-written file.
      for f in models.json codex_client_models.json; do
        install -m 0640 "$tmp/$f" "${dir}/.$f"
        mv -f "${dir}/.$f" "${dir}/$f"
      done
      [ -z "$live_failed" ]
    '';
  };
  # The proxy reads the catalog setting only at start. If it started before
  # the first good run (cli-proxy-api.nix skips missing files), restart it
  # once; afterwards it rereads the files every 3 hours by itself.
  enableInProxy = pkgs.writeShellScript "cli-proxy-api-catalog-enable" ''
    if [ -s ${dir}/models.json ] && [ -s ${dir}/codex_client_models.json ] &&
      ! ${pkgs.gnugrep}/bin/grep -q '^models:' /var/lib/cli-proxy-api/config.yaml; then
      # --no-block: this job is ordered before the proxy, so waiting for the
      # restart would wait on ourselves.
      ${pkgs.systemd}/bin/systemctl --no-block try-restart cli-proxy-api.service
    fi
  '';
in
{
  # setgid, so the files the job writes are in the proxy's group.
  systemd.tmpfiles.rules = [ "d ${dir} 2750 ${username} cli-proxy-api -" ];

  systemd.services.cli-proxy-api-catalog = {
    description = "Add OpenAI's current Codex models to CLIProxyAPI's catalogs";
    # The proxy reads the catalog setting only at start (cli-proxy-api.nix), so
    # run first on boot and deploys; it rereads the files every 3 hours.
    wantedBy = [ "multi-user.target" ];
    before = [ "cli-proxy-api.service" ];
    startAt = "hourly";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.HOME = "/home/${username}";
    serviceConfig = {
      Type = "oneshot";
      User = username;
      ExecStart = "${update}/bin/cli-proxy-api-catalog";
      # As root ("+"): the proxy's config and restarting it are not the user's.
      ExecStopPost = "+${enableInProxy}";
    };
  };
}
