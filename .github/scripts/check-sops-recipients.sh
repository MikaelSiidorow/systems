#!/usr/bin/env bash
set -euo pipefail

for tool in yq jq; do
  command -v "$tool" >/dev/null || {
    echo "Missing $tool" >&2
    exit 1
  }
done

# Keep the existing workstation file accessible until both machines have the PQ key.
if ! yq -o=json '.creation_rules' .sops.yaml | jq -e '
  length > 0 and all(.[];
    .path_regex == "^workstations/secrets/secrets\\.yaml$" or
    ((keys - ["path_regex", "encrypted_regex", "key_groups"]) == [] and
      (.key_groups | length == 1 and all(.[];
        keys == ["age"] and (.age | length > 0 and all(.[]; test("^age1pq1[0-9a-z]+$"))))))
  )' >/dev/null; then
  echo "Expected only post-quantum age recipients in .sops.yaml"
  exit 1
fi

# Find the encrypted MAC even in files outside secrets/ and in JSON.
# Accept only a single group of post-quantum age recipients.
bad=$(
  { git grep -IlzE 'ENC\[AES256_GCM,' -- ':!workstations/secrets/secrets.yaml' || [[ $? == 1 ]]; } |
    xargs -0 -r yq -N -o=json -I=0 '{"file": filename, "meta": .sops}' -- |
    jq -r '
      select(.meta |
        (.age | length) == 0 or
        any(.age[]; .recipient | test("^age1pq1[0-9a-z]+$") | not) or
        any(.key_groups, .pgp, .kms, .gcp_kms, .azure_kv, .hc_vault, .hckms; length > 0)
      ) | .file'
)
if [[ -n "$bad" ]]; then
  echo "Expected only post-quantum age recipients in:"
  echo "$bad"
  exit 1
fi
