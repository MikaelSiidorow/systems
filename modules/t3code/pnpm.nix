# pnpm's prebuilt native binary. T3 Code 0.1.16's lockfile needs pnpm 12.26,
# and nixpkgs stops at 12.9, which rejects it as outdated. Drop this with the
# 0.1.16 override in default.nix.
{
  lib,
  stdenv,
  fetchurl,
  nodejs-slim,
  autoPatchelfHook,
}:
let
  version = "12.26.0";
  platforms = {
    x86_64-linux = {
      name = "linux-x64";
      hash = "sha256-Zy9oQsxn8hQbHUUvRW2NyyYtCR5Gca+qPGEmZ4BuVM4=";
    };
    aarch64-darwin = {
      name = "darwin-arm64";
      hash = "sha256-5M85mVHWFm6YQ79QwHqROcW1968CPfzxgbaJgJwPjDo=";
    };
  };
  platform =
    platforms.${stdenv.hostPlatform.system}
      or (throw "pnpm ${version}: no prebuilt binary for ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "pnpm";
  inherit version;
  src = fetchurl {
    url = "https://registry.npmjs.org/@pnpm/exe.${platform.name}/-/exe.${platform.name}-${version}.tgz";
    inherit (platform) hash;
  };
  nativeBuildInputs = lib.optional stdenv.hostPlatform.isLinux autoPatchelfHook;
  buildInputs = lib.optional stdenv.hostPlatform.isLinux stdenv.cc.cc.lib;
  # Strip would cut the binary's appended Node single-executable blob.
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 pnpm "$out/bin/pnpm"
    ln -s pnpm "$out/bin/pnpx"
    runHook postInstall
  '';
  # fetchPnpmDeps runs its state-db fixup with this Node.
  passthru = { inherit nodejs-slim; };
  meta.mainProgram = "pnpm";
}
