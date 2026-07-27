-- A client-side turn key is opaque and durable locally; it is not a server
-- UUID. The authenticated access token supplies the server session UUID.
ALTER TABLE relay_jobs
  ALTER COLUMN client_turn_id TYPE varchar(128) USING client_turn_id::text;

ALTER TABLE relay_jobs
  DROP CONSTRAINT IF EXISTS relay_jobs_client_turn_id_check;

ALTER TABLE relay_jobs
  ADD CONSTRAINT relay_jobs_client_turn_id_check
  CHECK (client_turn_id ~ '^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$');
