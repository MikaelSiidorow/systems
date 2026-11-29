#!/usr/bin/env bash
# Lets Nix fetch infra's private flake inputs, saha and hirsi through it,
# whose URLs are ssh:// for the machines that have a key. Here git fetches
# them over HTTPS instead, with $GH_TOKEN: a GitHub App token that can read
# only those repos. Nix fetches through git, so the URLs stay as they are.
set -euo pipefail
: "${GH_TOKEN:?a token that can read the private inputs}"

owner=https://github.com/MikaelSiidorow
auth=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)
# The token is masked in the logs already; its encoded form isn't.
echo "::add-mask::$auth"
git config --global "url.$owner/.insteadOf" ssh://git@github.com/MikaelSiidorow/
for repo in saha hirsi; do
  git config --global "http.$owner/$repo.extraheader" "AUTHORIZATION: basic $auth"
done
