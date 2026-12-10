#!/usr/bin/env bash
# Lets Nix fetch infra's private flake inputs: saha (and hirsi through it)
# over HTTPS with $GH_TOKEN, and KatalystSoftware/katalyst over SSH with
# $KATALYST_DEPLOY_KEY.
set -euo pipefail
: "${GH_TOKEN:?a token that can read the private inputs}"
: "${KATALYST_DEPLOY_KEY:?a deploy key that can read KatalystSoftware/katalyst}"

owner=https://github.com/MikaelSiidorow
auth=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)
# The token is masked in the logs already; its encoded form isn't.
echo "::add-mask::$auth"
git config --global "url.$owner/.insteadOf" ssh://git@github.com/MikaelSiidorow/
for repo in saha hirsi; do
  git config --global "http.$owner/$repo.extraheader" "AUTHORIZATION: basic $auth"
done

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
printf '%s\n' "$KATALYST_DEPLOY_KEY" > "$HOME/.ssh/katalyst_deploy_key"
chmod 600 "$HOME/.ssh/katalyst_deploy_key"
# GitHub's published Ed25519 host key.
printf '%s\n' 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' >> "$HOME/.ssh/known_hosts"
chmod 600 "$HOME/.ssh/known_hosts"
git config --global core.sshCommand \
  "ssh -i $HOME/.ssh/katalyst_deploy_key -o IdentitiesOnly=yes -o UserKnownHostsFile=$HOME/.ssh/known_hosts -o StrictHostKeyChecking=yes"
