-- One-time preparation on the existing refinery database, after backup.
-- Run as postgres. Deliberately refuse an existing Hirsi role or publication.
\set ON_ERROR_STOP on
BEGIN;
DO $$
BEGIN
  IF current_database() <> 'refinery' OR current_setting('wal_level') <> 'logical' THEN
    RAISE EXCEPTION 'Expected the refinery database with logical replication';
  END IF;
  IF (SELECT count(*) FROM pg_replication_slots) + 2 > current_setting('max_replication_slots')::int
     OR EXISTS (SELECT FROM pg_replication_slots WHERE slot_name = 'refinery_hirsi') THEN
    RAISE EXCEPTION 'Check free slots and ownership of refinery_hirsi';
  END IF;
  IF (SELECT array_agg(schemaname || '.' || tablename ORDER BY schemaname, tablename)
      FROM pg_publication_tables WHERE pubname = '_refinery_metadata_0')
      IS DISTINCT FROM ARRAY['refinery.permissions', 'refinery.schemaVersions',
                             'refinery_0.clients',
                             'refinery_0.mutations', 'refinery_0.replicas'] THEN
    RAISE EXCEPTION 'Unexpected Zero metadata publication. Check the upstream shard.';
  END IF;
END $$;

CREATE ROLE refinery_hirsi LOGIN REPLICATION;
-- The replicator runs CREATE SCHEMA IF NOT EXISTS hirsi on each lease setup.
-- PostgreSQL checks CREATE even when the schema already exists.
GRANT CONNECT, CREATE ON DATABASE refinery TO refinery_hirsi;
GRANT USAGE ON SCHEMA public, refinery, refinery_0 TO refinery_hirsi;
GRANT SELECT ON public."user", public.content_idea, public.content_settings,
  public.content_artifact, refinery.permissions, refinery."schemaVersions",
  refinery_0.clients,
  refinery_0.mutations, refinery_0.replicas, refinery_0."publishedSchema" TO refinery_hirsi;
GRANT EXECUTE ON FUNCTION pg_logical_emit_message(boolean, text, text, boolean),
  pg_logical_emit_message(boolean, text, bytea, boolean) TO refinery_hirsi;

GRANT USAGE ON SCHEMA refinery_0 TO refinery;
GRANT SELECT, INSERT, UPDATE ON refinery_0.clients TO refinery;
GRANT SELECT, INSERT, DELETE ON refinery_0.mutations TO refinery;

-- Do not change Zero's publications, DDL triggers, cursors or replication slot.
CREATE PUBLICATION refinery_hirsi_sync FOR TABLE
  public."user", public.content_idea, public.content_settings, public.content_artifact;
CREATE ROLE refinery_hirsi_cvr LOGIN;
COMMIT;

-- CREATE DATABASE cannot run inside a transaction.
CREATE DATABASE refinery_hirsi_cvr OWNER refinery_hirsi_cvr;
REVOKE CONNECT ON DATABASE refinery_hirsi_cvr FROM PUBLIC;
