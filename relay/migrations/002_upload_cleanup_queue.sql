CREATE TABLE IF NOT EXISTS relay_upload_cleanup (
  upload_id uuid PRIMARY KEY,
  path_ciphertext bytea NOT NULL,
  path_nonce bytea NOT NULL,
  path_tag bytea NOT NULL,
  path_version integer NOT NULL,
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  next_attempt_at timestamptz NOT NULL DEFAULT now(),
  lease_owner varchar(128),
  lease_expires_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS relay_upload_cleanup_ready_idx
  ON relay_upload_cleanup(next_attempt_at, lease_expires_at);
