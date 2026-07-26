CREATE TABLE IF NOT EXISTS users (
  id uuid PRIMARY KEY,
  email_normalized varchar(254) NOT NULL UNIQUE,
  password_hash text NOT NULL,
  disabled_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS sessions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  refresh_token_hash char(64) NOT NULL UNIQUE,
  device_id varchar(128),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  replaced_by uuid REFERENCES sessions(id),
  last_used_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS sessions_active_user_idx ON sessions(user_id, expires_at) WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS model_profiles (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind varchar(16) NOT NULL CHECK (kind IN ('terra', 'sol', 'grok')),
  base_url text NOT NULL,
  model_id varchar(128) NOT NULL,
  display_name varchar(64) NOT NULL,
  effort varchar(16) NOT NULL CHECK (effort IN ('medium', 'high', 'xhigh')),
  revision integer NOT NULL CHECK (revision > 0),
  key_ciphertext bytea NOT NULL,
  key_nonce bytea NOT NULL,
  key_tag bytea NOT NULL,
  key_version integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(user_id, kind)
);
CREATE INDEX IF NOT EXISTS model_profiles_owner_idx ON model_profiles(user_id, kind);

CREATE TABLE IF NOT EXISTS relay_jobs (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  client_turn_id uuid NOT NULL,
  session_id uuid NOT NULL,
  profile_kind varchar(16) NOT NULL CHECK (profile_kind IN ('terra', 'sol', 'grok')),
  profile_revision integer NOT NULL CHECK (profile_revision > 0),
  payload_fingerprint char(64) NOT NULL,
  request_ciphertext bytea NOT NULL,
  request_nonce bytea NOT NULL,
  request_tag bytea NOT NULL,
  request_version integer NOT NULL,
  state varchar(16) NOT NULL CHECK (state IN ('queued', 'running', 'completed', 'failed', 'cancelled')),
  last_sequence integer NOT NULL DEFAULT 0 CHECK (last_sequence >= 0),
  visible_output boolean NOT NULL DEFAULT false,
  cancel_requested_at timestamptz,
  lease_owner varchar(128),
  lease_expires_at timestamptz,
  upstream_started_at timestamptz,
  terminal_status varchar(16) CHECK (terminal_status IN ('completed', 'failed', 'cancelled')),
  terminal_at timestamptz,
  acknowledged_at timestamptz,
  acknowledged_sequence integer,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(user_id, client_turn_id),
  CHECK (expires_at <= created_at + interval '7 days')
);
CREATE INDEX IF NOT EXISTS relay_jobs_owner_recovery_idx ON relay_jobs(user_id, state, updated_at DESC);
CREATE INDEX IF NOT EXISTS relay_jobs_queue_idx ON relay_jobs(state, created_at) WHERE state IN ('queued', 'running');
CREATE INDEX IF NOT EXISTS relay_jobs_reaper_idx ON relay_jobs(acknowledged_at, expires_at) WHERE terminal_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS relay_job_events (
  job_id uuid NOT NULL REFERENCES relay_jobs(id) ON DELETE CASCADE,
  seq integer NOT NULL CHECK (seq > 0),
  event_type varchar(32) NOT NULL CHECK (event_type IN ('phase', 'reasoning_summary_delta', 'text_delta', 'tool_activity', 'sources', 'terminal')),
  payload_ciphertext bytea NOT NULL,
  payload_nonce bytea NOT NULL,
  payload_tag bytea NOT NULL,
  payload_version integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(job_id, seq)
);
CREATE INDEX IF NOT EXISTS relay_job_events_replay_idx ON relay_job_events(job_id, seq);

CREATE TABLE IF NOT EXISTS relay_uploads (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  job_id uuid REFERENCES relay_jobs(id) ON DELETE CASCADE,
  mime_type varchar(32) NOT NULL CHECK (mime_type IN ('image/png', 'image/jpeg', 'image/webp')),
  byte_size integer NOT NULL CHECK (byte_size > 0),
  sha256 char(64) NOT NULL,
  path_ciphertext bytea NOT NULL,
  path_nonce bytea NOT NULL,
  path_tag bytea NOT NULL,
  path_version integer NOT NULL,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS relay_uploads_owner_idx ON relay_uploads(user_id, expires_at);
CREATE INDEX IF NOT EXISTS relay_uploads_reaper_idx ON relay_uploads(expires_at) WHERE job_id IS NULL;
