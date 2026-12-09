#!/bin/sh
set -eu

endpoint="http://rustfs.katalyst.svc.cluster.local:9000"
admin="$(cat /admin/access-key):$(cat /admin/secret-key)"

call() {
  curl --silent --show-error --fail-with-body --max-time 30 --aws-sigv4 aws:amz:us-east-1:s3 --user "$admin" "$@"
  echo
}

# Create a bucket idempotently (accept 200 Created or 409 BucketAlreadyOwnedByYou).
bucket() {
  code=$(curl --silent --show-error --max-time 30 --output /tmp/bucket-resp --write-out '%{http_code}' \
    --aws-sigv4 aws:amz:us-east-1:s3 --user "$admin" --request PUT "$endpoint/$1")
  case "$code" in
    200 | 409)
      echo "bucket $1 ready (HTTP $code)"
      ;;
    *)
      cat /tmp/bucket-resp >&2
      echo "failed creating bucket $1 (HTTP $code)" >&2
      exit 1
      ;;
  esac
}

policy() {
  call --request PUT "$endpoint/rustfs/admin/v3/add-canned-policy?name=$1" --data-binary @-
}

# Access and secret keys must be URL/JSON-safe (alphanumeric, `-`, `_`).
user() {
  access_key=$(cat "/users/$1/access-key")
  secret_key=$(cat "/users/$1/secret-key")
  call --request PUT "$endpoint/rustfs/admin/v3/add-user?accessKey=$access_key" \
    --header 'Content-Type: application/json' --data-binary @- <<EOF
{"secretKey": "$secret_key", "status": "enabled"}
EOF
  call --request PUT \
    "$endpoint/rustfs/admin/v3/set-user-or-group-policy?policyName=$2&userOrGroup=$access_key&isGroup=false"
  echo "user $access_key has policy $2"
}

tries=0
until curl --silent --fail --max-time 10 --output /dev/null "$endpoint/health/ready"; do
  tries=$((tries + 1))
  [ "$tries" -lt 60 ] || {
    echo "rustfs is not ready" >&2
    exit 1
  }
  sleep 5
done

# workerd cluster bucket (Durable Objects & leases under control-plane/).
bucket katalyst-cluster
policy katalyst-cluster <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:*"],
      "Resource": ["arn:aws:s3:::katalyst-cluster", "arn:aws:s3:::katalyst-cluster/*"]
    }
  ]
}
EOF
user katalyst-cluster katalyst-cluster

# Thread storage bucket (views, events, handoff bundles), kept isolated from cluster state.
bucket katalyst-threads
policy katalyst-threads <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:*"],
      "Resource": ["arn:aws:s3:::katalyst-threads", "arn:aws:s3:::katalyst-threads/*"]
    }
  ]
}
EOF
user katalyst-threads katalyst-threads
