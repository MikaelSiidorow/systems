#!/usr/bin/env bash
# Run from the repo root on Hestia. Bound Zsh even if the guard regresses.
set -euo pipefail
ZDOTDIR=$(nix build --no-link --print-out-paths ./infra#nixosConfigurations.hestia.config.home-manager.users.mikaelsiidorow.home-files)
export ZDOTDIR
ulimit -v 131072

for lookup in 'ls /nix/store/*/bin/node | head' $'print "hello\nworld" /nix/store/*/bin/node'; do
  if output=$(zsh -c "$lookup" 2>&1); then
    echo 'Expected Zsh to reject the broad lookup' >&2
    exit 1
  fi
  [[ $output == *'Broad Nix store glob blocked'* ]]
done
zsh -c '[[ /nix/store/example/bin/node == /nix/store/*/bin/node ]]'
[[ $(zsh -c 'print -r -- "/nix/store/*/bin/node"') == '/nix/store/*/bin/node' ]]
[[ $(zsh -c 'print ok # /nix/store/*/bin/node') == ok ]]
[[ $(zsh -c 'cat <<"EOF"
/nix/store/*/bin/node
EOF') == '/nix/store/*/bin/node' ]]
