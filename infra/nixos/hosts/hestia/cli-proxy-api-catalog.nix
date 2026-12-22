# CLIProxyAPI only routes and lists models in its catalogs, which
# router-for-me/models maintains by hand. Fill gaps from Codex's direct
# login and the native Claude Code model picker until upstream catches up.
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
  # Claude Code resolves aliases like "opus" during SDK initialization.
  # Keep only IDs and a capability flag. The rest can include account details.
  claudeFilter = pkgs.writeText "claude-models.jq" ''
    [ .[] | select(.type == "control_response" and .response.request_id == "catalog"
                   and .response.subtype == "success")
      | .response.response.models[]? | objects
      | select(.resolvedModel | strings | test("^claude-[a-z]+-[0-9]{1,3}(-[0-9]{1,3})?$"))
      | {id: .resolvedModel, requiresAdaptive: (.supportsAdaptiveThinking == true and .supportsThinkingOff == false)}
    ] | unique_by(.id) | select(length > 0)
  '';
  # The routing catalog: listed client models that no codex-* plan section
  # routes yet, cloned from the same-family entry in each section that has
  # one. Upstream updates its two catalogs separately, in either order, and
  # a model it routes anywhere keeps upstream's choice of plans.
  routingFilter = pkgs.writeText "routing-catalog.jq" ''
    def family: split("-") | last;
    # Only bridge new versions of a known Claude family. Compare numbers
    # (5.10 > 5.9), ignoring dated snapshots and deprecated picker entries.
    def version: split("-")[2:] | map(tonumber);
    def claudeAdditions:
      .claude as $up
      | [ $claude[0][] as $model
          | $model.id as $id
          | ($id | split("-")[1]) as $name
          | $up | map(select(.id | test("^claude-\($name)-[0-9]{1,3}(-[0-9]{1,3})?$")))
          | max_by(.id | version)
          | select(. != null and (.id | version) < ($id | version))
          | .id = $id
          | .display_name = ("Claude " + ($name[:1] | ascii_upcase) + $name[1:]
                             + " " + ($id | version | join(".")))
          | del(.description, .created)
          # Sonnet 5.6 dropped 5.5's between_tools mode.
          | if $model.requiresAdaptive then
              .thinking.zero_allowed = false | .thinking.dynamic_allowed = true | del(.thinking.disable_type)
            else . end
        ];
    [ to_entries[] | select(.key | startswith("codex-")) | .value[].id ] as $routed
    | [ $codex[0].models[]
        | select(.visibility == "list" and (.slug as $s | $routed | index($s) | not)) ] as $new
    | if .claude then .claude += claudeAdditions else . end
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

      if ! printf '%s\n' '{"type":"control_request","request_id":"catalog","request":{"subtype":"initialize"}}' |
        CLAUDE_CONFIG_DIR="$tmp/claude" timeout 30 "$HOME/.local/bin/claude" --bare -p \
          --input-format stream-json --output-format stream-json --verbose \
          --no-session-persistence --strict-mcp-config --tools "" --setting-sources "" |
        jq -se -f ${claudeFilter} > "$tmp/claude-models.json"; then
        live_failed=1
        echo "Claude Code discovery failed; keeping the last resolved IDs" >&2
        if [ -s "${dir}/claude-models.json" ]; then
          cp "${dir}/claude-models.json" "$tmp/claude-models.json"
        else
          echo '[]' > "$tmp/claude-models.json"
        fi
      fi

      jq --slurpfile live "$tmp/live.json" -f ${codexFilter} \
        "$tmp/up-codex.json" > "$tmp/codex_client_models.json"
      jq --slurpfile codex "$tmp/codex_client_models.json" \
        --slurpfile claude "$tmp/claude-models.json" -f ${routingFilter} \
        "$tmp/up-models.json" > "$tmp/models.json"

      jq -r --slurpfile up "$tmp/up-codex.json" \
        '($up[0].models | map(.slug)) as $u | .models[].slug | select(. as $s | $u | index($s) | not) | "adding " + .' \
        "$tmp/codex_client_models.json"
      jq -r --slurpfile up "$tmp/up-models.json" \
        '([.claude[]?.id] - [$up[0].claude[]?.id])[] | "adding " + .' "$tmp/models.json"
      # Rename into place, so the proxy never reads a half-written file.
      for f in models.json codex_client_models.json claude-models.json; do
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
    description = "Add current Claude Code and Codex models to CLIProxyAPI's catalogs";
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
