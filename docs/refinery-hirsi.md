# Refinery Hirsi cutover on Olympus

The active Flux path remains `./k8s/refinery`. Merging the staged overlay
changes no running workload. Keep the existing deployment and release
automation until the private release and the maintenance window are ready.
Refinery has no browser installations to transfer.

## Before scheduling downtime

1. Use the private shared `hirsi-replicator` and `hirsi-syncer` releases for
   the commit pinned in Refinery's `pilot/hirsi-revision`. Release
   `refinery/app` from Refinery after its browser and recovery tests pass
   against that pair. Record all three
   linux/amd64 image digests.
   In the activation change, replace each `newTag` in
   [the overlay](../k8s/refinery-hirsi/kustomization.yaml) with its
   `digest: sha256:…`. The app digest covers both web and callbacks.
   Check the rendered images, including the syncer's init container.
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
3. Prove image pull access on Olympus. Run the following in a shell with
   the reviewed overlay and disposable test pod names. Check each resulting
   image ID against the release. A failed pull blocks cutover.

```bash
set -euo pipefail
for component in app replicator syncer; do
  package=hirsi-$component
  if [[ $component == app ]]; then package=refinery/app; fi
  image=$(IMAGE="ghcr.io/mikaelsiidorow/$package" yq -r '.images[] | select(.name == strenv(IMAGE)) | .name + "@" + .digest' k8s/refinery-hirsi/kustomization.yaml)
  [[ $image =~ @sha256:[a-f0-9]{64}$ ]]
  pod="refinery-pull-$component"
  kubectl -n refinery run "$pod" --image="$image" --image-pull-policy=Always --restart=Never \
    --overrides='{"spec":{"automountServiceAccountToken":false,"imagePullSecrets":[{"name":"refinery-ghcr"}]}}' \
    --command -- /bin/sh -c true
  kubectl -n refinery wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$pod" --timeout=2m
  kubectl -n refinery get "pod/$pod" -o jsonpath='{.status.containerStatuses[0].imageID}{"\n"}'
  kubectl -n refinery delete "pod/$pod"
done
```

4. Rehearse on an isolated restore of the actual database with integrations
   disabled. Confirm the application database, role and shard are `refinery`,
   `refinery` and `refinery_0`. Verify five current Drizzle migrations and
   no pending migrations. Keep the app encryption key. Check that the host
   has spare WAL senders, two free logical slots, memory and disk for WAL,
   two replica copies and the Litestream snapshot. Local-path claims are
   on one node and their requested sizes are not quotas. Monitor actual
   disk use. Test k3s NetworkPolicy enforcement and review existing policies
   for additive ingress allows.
5. Record the running app and Zero image digests and the old slot, roles,
   grants, publications and trigger definitions. Prepare a rollback change
   using the base path with the recorded digests. Keep the old Zero PVC
   and slot. The old slot retains WAL during the rollback period.

## In the approved window

1. Pause both application release pipelines. Apply
   `kubectl apply -f k8s/refinery-hirsi/maintenance.yaml` outside Flux.
   Confirm external requests to both public hosts cannot reach the app or
   upgrade a sync connection. This policy must stay in place through
   verification. Expect temporary ingress alarms.
2. Suspend the refinery Flux Kustomization in Git so the parent cannot
   reverse it. Wait for suspension before scaling down `refinery-app` and
   `refinery-zero` in namespace `refinery`. Wait for old pods and database
   writers to stop. Follow Refinery's `pilot/maintenance.md` to take a
   fresh backup, restore it elsewhere and compare all six application tables.
   Abort on any error or mismatch.
3. Run [prepare.sql](../k8s/refinery-hirsi/prepare.sql) **once** as the
   PostgreSQL administrator against the existing database after verifying
   the backup. It leaves application rows, Zero metadata, publications and
   event triggers in place. It adds a four-table publication and grants,
   creates two roles and provisions a separate CVR database. The database
   creation is outside the transaction. If it fails, inspect the committed
   roles and repair the database step only. Never run the disposable
   `standalone.sql` or pilot publication reset on this database. Set `OLYMPUS`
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
   the private stream. Verify the public app returns 404 for direct sync
   callback requests. Use private port forwarding to check views as an
   approved user. Keep mutation and rejection tests on the isolated copy.
6. Only after acceptance, remove the temporary block with
   `kubectl delete -f k8s/refinery-hirsi/maintenance.yaml`. Confirm the
   public site and WebSocket upgrade under `refinery-zero.miksu.app/sync/`.
   Gatus checks reachability and TLS. Use Alloy telemetry, Loki and pod
   health for the replicator and syncer. Monitor both slots' retained WAL and
   host disk until separate approval to retire Zero. Keep the old public
   release automation disabled. Flux owns subsequent digest promotions.

## Rollback

Keep or reapply the maintenance policy. Suspend reconciliation and wait
for it, stop all four Hirsi-era deployments and check for writes. Revert
to the prepared base and previous image digests, resume reconciliation and
verify the original Zero slot can catch up. Compare the PostgreSQL records
again before reopening. Preserve the Hirsi slot, databases, PVCs and
secrets pending acceptance. If records differ, keep traffic closed and
restore separately, reconciling later accepted writes before any redirect.
Never overwrite the live database with an earlier dump.
