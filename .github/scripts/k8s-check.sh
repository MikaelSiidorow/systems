#!/usr/bin/env bash
# Validate the rendered Flux Kustomizations and HelmReleases and k3s
# HelmCharts, plus the HelmChart and FluxInstance manifests themselves,
# against the Kubernetes and CRD schemas.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

readonly crd_schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

.github/scripts/k8s-render.sh "$out"

# Validate the staged Refinery overlay without making it a Flux target.
kustomize build k8s/refinery-hirsi | yq 'del(.sops)' >"$out/staged-refinery-hirsi.yaml"

manifests=(infra/nixos/hosts/olympus/*-helmchart.yaml k8s/refinery-hirsi/maintenance.yaml)
if [[ -f infra/nixos/hosts/olympus/flux-instance.yaml ]]; then
  manifests+=(infra/nixos/hosts/olympus/flux-instance.yaml)
fi

# The Kubernetes version matches k8s-render.sh. Charts' own CRD definitions
# have no published schema; their custom resources are still checked against
# the CRD catalog.
kubeconform -strict -summary \
  -kubernetes-version 1.35.0 \
  -skip CustomResourceDefinition \
  -schema-location default \
  -schema-location "$crd_schemas" \
  "${manifests[@]}" "$out"/*.yaml
