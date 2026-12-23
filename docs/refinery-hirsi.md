# Refinery Hirsi cutover on Olympus

The active Flux path remains `./k8s/refinery`. Merging the staged overlay
changes no running workload. Automatic promotion is disabled. Keep the
existing app and Zero tags frozen. Refinery has no browser installations
to transfer. Run commands from the Systems root unless noted.

## Before scheduling downtime

1. Use the private shared `hirsi-replicator` and `hirsi-syncer` releases for
   the digests pinned in Refinery's `tests/integration/compose.yaml`. Release
   `refinery/app` from Refinery after its browser and recovery tests pass
   against that pair. Record all three
   linux/amd64 image digests.
   Before testing pulls, replace the app `newTag` in the inactive
   `k8s/refinery-hirsi/kustomization.yaml` with its
   `digest: sha256:…`. The app digest covers both web and callbacks.
   Verify both Hirsi digests against the pin and check the rendered images,
   including the syncer's init container.
2. Stage two SOPS-encrypted Secrets in namespace `refinery` using the
   [cluster recipients](deploying.md). Add the encrypted resources to
   the **base** in a preparatory change so Flux can reconcile them before
   the outage. Never commit plaintext.
   - `refinery-ghcr` has type `kubernetes.io/dockerconfigjson`. Its
     `.dockerconfigjson` holds a GHCR pull-only credential authorized for
     all three private packages.
   - `refinery-hirsi` has type `Opaque`. Use a new replicator password in
     `HIRSI_PG_PASSWORD`, a random shared stream token in
     `ZERO_CHANGE_STREAMER_SECRET` and a PostgreSQL connection URI in
     `ZERO_CVR_DB` for role and database `refinery_hirsi_cvr`, host
     `refinery-db` and port 5432. Percent-encode the separate CVR password.
     Keep the database passwords in the protected operations store for
     provisioning and rotation. The old Zero superuser credential is not
     used by Hirsi.
3. Record the running app and Zero registry digests as `OLD_APP` and
   `OLD_ZERO` (each `sha256:…`). Prepare a rollback change pinning both
   in the base. The app package is already private. The base uses
   `imagePullPolicy: Always` and has no explicit pull secret. Test both
   active tags and rollback digests with the base's own credentials on
   Olympus, then the staged digests with `refinery-ghcr`. Compare the
   reported image IDs with the release manifests. If a base pull fails,
   fix and retest its credentials before scheduling downtime. Keep those
   credentials in the rollback change. Use Bash with the Olympus context
   and Mike Farah's `yq` v4.

```bash
set -euo pipefail
probe() (
  local image=$1 pod="refinery-pull-$BASHPID" secrets=${2:-'[]'}
  kubectl -n refinery run "$pod" --image="$image" --image-pull-policy=Always --restart=Never \
    --overrides="{\"spec\":{\"automountServiceAccountToken\":false,\"imagePullSecrets\":$secrets}}" \
    --command -- /bin/sh -c true
  trap 'kubectl -n refinery delete "pod/$pod" --ignore-not-found' EXIT
  kubectl -n refinery wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$pod" --timeout=2m
  kubectl -n refinery get "pod/$pod" -o jsonpath='{.status.containerStatuses[0].imageID}{"\n"}'
)
for component in app zero; do
  base="ghcr.io/mikaelsiidorow/refinery/$component"
  digest=${OLD_APP:?}
  if [[ $component == zero ]]; then digest=${OLD_ZERO:?}; fi
  [[ $digest =~ ^sha256:[a-f0-9]{64}$ ]]
  secrets=$(yq -o=json -I=0 '.spec.template.spec.imagePullSecrets // []' "k8s/refinery/$component-deployment.yaml")
  probe "$base:production" "$secrets"
  probe "$base@$digest" "$secrets"
done
for component in app replicator syncer; do
  package=hirsi-$component
  if [[ $component == app ]]; then package=refinery/app; fi
  image=$(IMAGE="ghcr.io/mikaelsiidorow/$package" yq -r '.images[] | select(.name == strenv(IMAGE)) | .name + "@" + .digest' k8s/refinery-hirsi/kustomization.yaml)
  [[ $image =~ @sha256:[a-f0-9]{64}$ ]]
  probe "$image" '[{"name":"refinery-ghcr"}]'
done
```

4. Rehearse on an isolated restore of the actual database with integrations
   disabled. Confirm the application database, role and shard are `refinery`,
   `refinery` and `refinery_0`. Verify five current Drizzle migrations and
   no pending migrations. Keep the app encryption key. Restore the original
   owners, grants and Zero DDL triggers. Rehearse the SQL and startup below
   with the staged roles, SCRAM, stream secret and read-only syncer backup
   mount. Restart both services. Confirm lease DDL succeeds as
   `refinery_hirsi` with the triggers enabled and no permission error on
   `publishedSchema`. Stop on failure and review the grants before retrying
   on a fresh copy. Test approved views, ownership, writes, rejection and
   refusal of a foreign WebSocket origin on this isolated stack.
5. Record the old slot, roles, grants, publications and trigger definitions.
   Keep the old Zero PVC and slot. The old slot retains WAL during the
   rollback period. Check for spare WAL senders, two free logical slots,
   memory and disk for WAL,
   two replica copies and the Litestream snapshot. Local-path claims are
   on one node and their requested sizes are not quotas. Monitor actual
   disk use. Test k3s NetworkPolicy enforcement and review existing policies
   for additive ingress allows.

## In the approved window

1. Hold manual releases and unrelated deployments. Apply
   `kubectl apply -f k8s/refinery-hirsi/maintenance.yaml` outside Flux.
   Confirm external requests to both public hosts cannot reach the app or
   upgrade a sync connection. This policy must stay in place through
   verification. Expect ingress alarms. The Systems Deploy smoke job can
   time out waiting for suspended Flux revisions or fail ingress probes
   while traffic is blocked. Investigate unrelated failures immediately.
2. Suspend the refinery Flux Kustomization in Git so the parent cannot
   reverse it. Wait for suspension before scaling down `refinery-app` and
   `refinery-zero` in namespace `refinery`. Wait for old pods and database
   writers to stop. From the Refinery checkout follow `docs/MIGRATION.md`
   to take a fresh backup, restore it elsewhere and compare all six
   application tables. Abort on any error or mismatch. Return to Systems.
3. Run [prepare.sql](../k8s/refinery-hirsi/prepare.sql) **once** as the
   PostgreSQL administrator against the existing database after verifying
   the backup. It leaves application rows, Zero metadata, publications and
   event triggers in place. It adds a four-table publication and grants,
   creates two roles and provisions a separate CVR database. The database
   creation is outside the transaction. If it fails, inspect the committed
   roles and repair the database step only. Never run the disposable
   `standalone.sql` or test publication reset on this database. Set `OLYMPUS`
   to the verified Olympus SSH host.

```bash
ssh root@"${OLYMPUS:?}" 'runuser -u postgres -- psql -X -d refinery' < k8s/refinery-hirsi/prepare.sql
```

   Use interactive psql `\password refinery_hirsi` and
   `\password refinery_hirsi_cvr` as postgres with the staged passwords.
   Verify SCRAM authentication over the single-node pod bridge. Only the
   replicator requires replication privileges. It also needs CREATE on the
   refinery database to initialize its lease schema at every startup.
4. Activate with a reviewed change to
   `k8s/clusters/olympus/refinery.yaml`. Set `spec.path` to
   `./k8s/refinery-hirsi`, remove suspension, and reconcile. Keep the
   separate maintenance policy. Zero stays at zero replicas. The app
   and private callback instance share the app image and migration lock.
   Only the syncer may reach callbacks and the replicator. The two pods have
   independent data claims. The replicator writes to the shared backup claim
   and the syncer mounts it read-only. This is a replica bootstrap copy,
   never a substitute for the PostgreSQL backup.
5. Wait for readiness and compare the application manifest again **before**
   any login. Check replicator `/ready` on 4850, syncer logs for completed
   restore and CVR setup, and the slot `refinery_hirsi` for advancing WAL.
   A TCP listener alone can be present while restoration is in progress.
   Zero's stored `publishedSchema` may describe its broader publication.
   If the replicator warns of a mismatch, confirm both active publication lists
   and the four replicated application tables. Keep DDL frozen during the
   rollout and rehearse a fresh replica copy before future schema changes.
   Confirm a pod outside the syncer cannot reach `refinery-callbacks` or
   the private stream. Port-forward `service/refinery-app` on port 80 to
   check `/api/version` and confirm both sync callback POSTs return 404.
   Browser login and sync use the public HTTPS origins and cannot be tested
   through this tunnel.
6. Only after acceptance, remove the temporary block with
   `kubectl delete -f k8s/refinery-hirsi/maintenance.yaml`. Confirm the
   public site and WebSocket upgrade under `refinery-zero.miksu.app/sync/`.
   Immediately verify approved read-only views in the browser. Reapply the
   block on failure. Rerun the Deploy smoke job and require it to pass.
   Gatus checks reachability and TLS. Use Alloy telemetry, Loki and pod
   health for the replicator and syncer. Monitor both slots' retained WAL and
   host disk until separate approval to retire Zero. Keep the old public
   release automation disabled. Flux owns subsequent digest promotions.

## Rollback

Keep or reapply the maintenance policy. Suspend reconciliation and wait
for it, stop all four Hirsi-era deployments and check for writes. Revert
to the prepared base and previous image digests, resume reconciliation and
verify the original Zero slot can catch up. Compare the PostgreSQL records
again before reopening. Login or session renewal can change the session
digest. Account for each difference, including accepted writes, and keep
traffic closed until reconciled. Restore separately if needed. Preserve
the Hirsi databases, PVCs, secrets and slot for investigation. Monitor
retained WAL and free disk until the inactive slot is explicitly retired.
Never overwrite the live database with an earlier dump.
