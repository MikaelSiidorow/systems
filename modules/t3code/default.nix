{
  pkgs,
  inputs,
  codex ? inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.codex,
  claude ? inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default,
  # Antigravity CLI, on hosts that run it. Unset leaves T3 without it.
  antigravity ? null,
  # Local OTLP/HTTP endpoint for T3's own spans. Unset keeps T3's OTel SDK off.
  # Metrics and logs stay off either way, and the relay's tracing stays off
  # while T3CODE_TELEMETRY_ENABLED is false. On the work Mac, only ever its local
  # collector.
  otlpTracesUrl ? null,
  # More packages for the PATH T3 runs with, after the providers.
  extraPathPackages ? [ ],
}:
let
  upstream = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.t3code;
  # llm-agents is stuck on 0.1.14 (its update jobs time out,
  # numtide/llm-agents.nix#12706). This builds 0.1.16 from source on each
  # host. Drop it once llm-agents ships 0.1.16. The Rust helpers stay on
  # llm-agents' source.
  unwrapped =
    if pkgs.lib.versionAtLeast upstream.version "0.1.16" then
      upstream.unwrapped
    else
      # 0.1.16's lockfile needs pnpm 12.26; older pnpm rejects it as outdated.
      (upstream.unwrapped.override { pnpm_11 = runtimePkgs.callPackage ./pnpm.nix { }; }).overrideAttrs
        (old: rec {
          version = "0.1.16";
          src = pkgs.fetchFromGitHub {
            owner = "pingdotgg";
            repo = "t3code";
            tag = "v${version}";
            hash = "sha256-g7iwYrCBnxcIZ/oOC7JmHyY3Z32dVq6R5j0+1MJtw8M=";
          };
          pnpmDeps = old.pnpmDeps.overrideAttrs {
            inherit src;
            # pnpm 12 fetches each platform's own native packages.
            outputHash =
              {
                x86_64-linux = "sha256-1XoFlocX3y1ooVNEarvs5JI2STwzPNSq1b9RnJT9m84=";
                aarch64-darwin = "sha256-I6ZxEp3DFggj07Pcwak/+RkfUhu9HI8VRB4c5NtKlAU=";
              }
              .${pkgs.stdenv.hostPlatform.system};
          };
          # 0.1.15 minifies the server bundle, which mangles the local names
          # patches.nix anchors on. Keep it readable.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace apps/server/vite.config.ts --replace-fail "minify: true," "minify: false,"
          '';
          preBuild =
            builtins.replaceStrings
              [ "update-release-package-versions.ts ${old.version}" ]
              [ "update-release-package-versions.ts ${version}" ]
              old.preBuild;
        });
  runtimePkgs = inputs.llm-agents.inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  telemetryFlags = pkgs.lib.escapeShellArgs (
    [
      "--set"
      "T3CODE_TELEMETRY_ENABLED"
      "false"
      "--set"
      "T3CODE_OTEL_SDK_DISABLED"
      (if otlpTracesUrl == null then "true" else "false")
    ]
    ++ pkgs.lib.optionals (otlpTracesUrl != null) [
      "--set"
      "T3CODE_OTLP_TRACES_URL"
      otlpTracesUrl
    ]
  );
  # Patch cached build outputs so Electron and the web/server bundle need no rebuild.
  patched =
    pkgs.runCommand "t3code-${unwrapped.version}"
      {
        outputs = [
          "out"
          "desktop"
        ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        passthru = {
          inherit (unwrapped)
            version
            appName
            src
            pnpmDeps
            resourceMonitor
            ;
        };
        inherit (upstream) meta;
      }
      ''
        mkdir -p "$out" "$desktop"
        cp -r --preserve=mode ${unwrapped}/. "$out/"
        cp -r --preserve=mode ${unwrapped.desktop}/. "$desktop/"
        chmod -R u+w "$out" "$desktop"

        ${pkgs.lib.getExe runtimePkgs.nodejs_24} ${./apply-patches.mjs} \
          "$out/libexec/t3code/apps/server/dist" ${pkgs.writeText "t3code-patches.json" (builtins.toJSON (import ./patches.nix))}

        rm "$out/bin/t3" "$desktop/bin/t3code-desktop" \
          "$desktop/libexec/t3code/apps/server"
        ln -s "$out/libexec/t3code/apps/server" "$desktop/libexec/t3code/apps/server"
        makeWrapper ${pkgs.lib.getExe runtimePkgs.nodejs_24} "$out/bin/t3" \
          --add-flags "$out/libexec/t3code/apps/server/dist/bin.mjs" \
          ${telemetryFlags}
        makeWrapper ${pkgs.lib.getExe runtimePkgs.electron_44} "$desktop/bin/t3code-desktop" \
          --add-flags "$desktop/libexec/t3code/apps/desktop" \
          ${telemetryFlags} \
          --inherit-argv0
      '';
  direnvWrapper =
    name: executable:
    pkgs.writeShellScriptBin name ''
      export DIRENV_LOG_FORMAT=
      # A blocked or broken .envrc makes `direnv exec` exit before the agent
      # starts, which T3 reports only as exit code 1. Run without it instead.
      if ${pkgs.direnv}/bin/direnv exec "$PWD" ${pkgs.coreutils}/bin/true >/dev/null 2>&1; then
        exec ${pkgs.direnv}/bin/direnv exec "$PWD" ${executable} "$@"
      fi
      echo "${name}: direnv could not load $PWD; starting without it" >&2
      exec ${executable} "$@"
    '';
  direnvProviders = [
    (direnvWrapper "codex-direnv" "${codex}/bin/codex")
    (direnvWrapper "claude-direnv" "${claude}/bin/claude")
  ]
  # T3 runs only an executable named agy or antigravity as `agy acp`, so this
  # wrapper cannot follow the -direnv naming.
  ++ pkgs.lib.optional (antigravity != null) (direnvWrapper "antigravity" "${antigravity}/bin/agy");
in
(upstream.override {
  t3code-unwrapped = patched;
  providerPackages = [
    codex
    claude
    pkgs.git
    pkgs.git-lfs
    pkgs.gh
  ]
  ++ direnvProviders
  ++ extraPathPackages;
}).overrideAttrs
  (previous: {
    passthru = previous.passthru // {
      inherit direnvProviders;
    };
  })
