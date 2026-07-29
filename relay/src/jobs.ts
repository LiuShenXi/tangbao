import { randomUUID } from 'node:crypto';
import type { PoolClient } from 'pg';
import type {
  CreateJobInput, JobDescriptor, JobState, ModelKind, ProfileProjection, RelayEvent,
  RelayEventWithoutSequence, SafeRelayError, TerminalStatus
} from './contracts.js';
import { isTerminalState, relayEventSchema, relayEventWithoutSequenceSchema } from './contracts.js';
import type { EncryptedValue, Keyring } from './crypto.js';
import { equalFingerprint, hmacFingerprint } from './crypto.js';
import type { PostgresDatabase } from './db.js';
import { RelayHttpError } from './errors.js';
import { leaseRecoveryAction } from './lease-recovery.js';
import type { ProfileService } from './profiles.js';

type JobRow = {
  id: string;
  user_id: string;
  client_turn_id: string;
  profile_kind: ModelKind;
  profile_revision: number;
  payload_fingerprint: string;
  request_ciphertext: Buffer;
  request_nonce: Buffer;
  request_tag: Buffer;
  request_version: number;
  state: JobState;
  last_sequence: number;
  visible_output: boolean;
  cancel_requested_at: Date | null;
  lease_owner: string | null;
  lease_expires_at: Date | null;
  upstream_started_at: Date | null;
  terminal_status: TerminalStatus | null;
  expires_at: Date;
};

type ClaimedJobRow = JobRow & { queued_to_claimed_ms: number };

type EventRow = {
  seq: number;
  event_type: string;
  payload_ciphertext: Buffer;
  payload_nonce: Buffer;
  payload_tag: Buffer;
  payload_version: number;
};

export type JobSnapshot = {
  input: string;
  history: CreateJobInput['history'];
  uploadIds: string[];
  profile: ProfileProjection & { apiKey: string };
};

export type ClaimedJob = {
  id: string;
  profileKind: ModelKind;
  profileRevision: number;
  queuedToClaimedMs: number;
  snapshot: JobSnapshot;
};

export type ReapedUpload = {
  id: string;
  mime_type: 'image/png' | 'image/jpeg' | 'image/webp';
  byte_size: number;
  path_ciphertext: Buffer;
  path_nonce: Buffer;
  path_tag: Buffer;
  path_version: number;
};

export class JobService {
  public constructor(
    private readonly database: PostgresDatabase,
    private readonly profiles: ProfileService,
    private readonly keyring: Keyring,
    private readonly fingerprintKey: Buffer,
    private readonly retentionMs: number,
    private readonly leaseMs: number,
    private readonly jobMaxMs: number
  ) {}

  public async create(userId: string, relaySessionId: string, input: CreateJobInput): Promise<JobDescriptor> {
    const fingerprint = hmacFingerprint(this.fingerprintKey, fingerprintPayload(input));
    const existing = await this.findByTurn(userId, input.clientTurnId);
    if (existing !== undefined) return matchExisting(existing, fingerprint);

    const profile = await this.profiles.getWithSecret(userId, input.profileKind);
    let apiKey = profile.apiKey;
    try {
      const snapshot: JobSnapshot = {
        input: input.input,
        history: input.history,
        uploadIds: [...input.uploadIds],
        profile: { ...profile.projection, apiKey }
      };
      const encrypted = this.keyring.encrypt(JSON.stringify(snapshot));
      const jobId = randomUUID();
      return await this.database.transaction(async (client) => {
        await this.assertUploadsAvailable(client, userId, input.uploadIds);
        const inserted = await client.query<JobRow>(
          `INSERT INTO relay_jobs (
           id, user_id, client_turn_id, session_id, profile_kind, profile_revision, payload_fingerprint,
             request_ciphertext, request_nonce, request_tag, request_version, state, expires_at
           ) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, 'queued',
             now() + ($12::bigint * interval '1 millisecond'))
           ON CONFLICT (user_id, client_turn_id) DO NOTHING
           RETURNING ${jobColumns()}`,
          [
            jobId, userId, input.clientTurnId, relaySessionId, input.profileKind, profile.projection.revision,
            fingerprint, encrypted.ciphertext, encrypted.nonce, encrypted.tag, encrypted.version,
            this.retentionMs
          ]
        );
        const row = inserted.rows[0];
        if (row !== undefined) {
          if (input.uploadIds.length > 0) {
            await client.query(
              'UPDATE relay_uploads SET job_id = $1 WHERE user_id = $2 AND id = ANY($3::uuid[]) AND job_id IS NULL',
              [jobId, userId, input.uploadIds]
            );
          }
          return descriptor(row);
        }
        const duplicate = await findByTurn(client, userId, input.clientTurnId);
        if (duplicate === undefined) throw new RelayHttpError(500, 'internal');
        return matchExisting(duplicate, fingerprint);
      });
    } finally {
      apiKey = '';
    }
  }

  public async snapshot(userId: string, jobId: string): Promise<JobDescriptor> {
    const result = await this.database.query<JobRow>(
      `SELECT ${jobColumns()} FROM relay_jobs WHERE id = $1 AND user_id = $2`, [jobId, userId]
    );
    const row = result.rows[0];
    if (row === undefined) throw new RelayHttpError(404, 'not_found');
    return descriptor(row);
  }

  public async events(userId: string, jobId: string, afterSequence: number, limit = 200): Promise<RelayEvent[]> {
    const ownership = await this.database.query<{ id: string }>('SELECT id FROM relay_jobs WHERE id = $1 AND user_id = $2', [jobId, userId]);
    if (ownership.rowCount === 0) throw new RelayHttpError(404, 'not_found');
    const result = await this.database.query<EventRow>(
      `SELECT seq, event_type, payload_ciphertext, payload_nonce, payload_tag, payload_version
       FROM relay_job_events WHERE job_id = $1 AND seq > $2 ORDER BY seq ASC LIMIT $3`, [jobId, afterSequence, limit]
    );
    return result.rows.map((row) => this.decryptEvent(row));
  }

  public async acknowledge(userId: string, jobId: string, lastSequence: number): Promise<void> {
    await this.database.transaction(async (client) => {
      const result = await client.query<JobRow>(
        `SELECT ${jobColumns()} FROM relay_jobs WHERE id = $1 AND user_id = $2 FOR UPDATE`, [jobId, userId]
      );
      const row = result.rows[0];
      if (row === undefined) throw new RelayHttpError(404, 'not_found');
      if (!isTerminalState(row.state)) throw new RelayHttpError(409, 'delivery_not_terminal');
      if (lastSequence !== row.last_sequence) throw new RelayHttpError(409, 'delivery_cursor_invalid');
      await client.query(
        `UPDATE relay_jobs SET acknowledged_at = COALESCE(acknowledged_at, now()),
         acknowledged_sequence = COALESCE(acknowledged_sequence, $2), updated_at = now() WHERE id = $1`, [jobId, lastSequence]
      );
    });
  }

  public async cancel(userId: string, jobId: string): Promise<JobDescriptor> {
    return this.database.transaction(async (client) => {
      const result = await client.query<JobRow>(
        `SELECT ${jobColumns()} FROM relay_jobs WHERE id = $1 AND user_id = $2 FOR UPDATE`, [jobId, userId]
      );
      const row = result.rows[0];
      if (row === undefined) throw new RelayHttpError(404, 'not_found');
      if (isTerminalState(row.state)) return descriptor(row);
      await client.query('UPDATE relay_jobs SET cancel_requested_at = now(), updated_at = now() WHERE id = $1', [jobId]);
      await this.appendInTransaction(client, row, { type: 'terminal', status: 'cancelled', code: 'cancelled', retryable: false });
      const refreshed = await client.query<JobRow>(`SELECT ${jobColumns()} FROM relay_jobs WHERE id = $1`, [jobId]);
      const updated = refreshed.rows[0];
      if (updated === undefined) throw new RelayHttpError(500, 'internal');
      return descriptor(updated);
    });
  }

  public async claim(workerId: string): Promise<ClaimedJob | undefined> {
    const result = await this.database.query<ClaimedJobRow>(
      `WITH candidate AS (
        SELECT id FROM relay_jobs
        WHERE state = 'queued' AND expires_at > now() AND cancel_requested_at IS NULL
        ORDER BY created_at ASC FOR UPDATE SKIP LOCKED LIMIT 1
      )
      UPDATE relay_jobs job SET state = 'running', lease_owner = $1,
        lease_expires_at = now() + ($2::bigint * interval '1 millisecond'), updated_at = now()
      FROM candidate WHERE job.id = candidate.id
      RETURNING ${jobColumns('job')},
        (EXTRACT(EPOCH FROM (now() - job.created_at)) * 1000)::integer AS queued_to_claimed_ms`,
      [workerId, this.leaseMs]
    );
    const row = result.rows[0];
    if (row === undefined) return undefined;
    return {
      id: row.id,
      profileKind: row.profile_kind,
      profileRevision: row.profile_revision,
      queuedToClaimedMs: row.queued_to_claimed_ms,
      snapshot: this.decryptSnapshot(row)
    };
  }

  public async markUpstreamStarted(jobId: string, workerId: string): Promise<boolean> {
    const result = await this.database.query(
      `UPDATE relay_jobs SET upstream_started_at = now(), updated_at = now()
       WHERE id = $1 AND state = 'running' AND lease_owner = $2 AND upstream_started_at IS NULL
       AND cancel_requested_at IS NULL`, [jobId, workerId]
    );
    return result.rowCount === 1;
  }

  public async heartbeat(jobId: string, workerId: string): Promise<boolean> {
    const result = await this.database.query(
      `UPDATE relay_jobs SET lease_expires_at = now() + ($3::bigint * interval '1 millisecond'), updated_at = now()
       WHERE id = $1 AND state = 'running' AND lease_owner = $2`, [jobId, workerId, this.leaseMs]
    );
    return result.rowCount === 1;
  }

  public async cancellationRequested(jobId: string): Promise<boolean> {
    const result = await this.database.query<{ cancel_requested_at: Date | null; state: JobState }>(
      'SELECT cancel_requested_at, state FROM relay_jobs WHERE id = $1', [jobId]
    );
    const row = result.rows[0];
    return row === undefined || row.cancel_requested_at !== null || isTerminalState(row.state);
  }

  public async ownsLease(jobId: string, workerId: string): Promise<boolean> {
    const result = await this.database.query<{ state: JobState; lease_owner: string | null }>(
      'SELECT state, lease_owner FROM relay_jobs WHERE id = $1', [jobId]
    );
    const row = result.rows[0];
    return row !== undefined && row.state === 'running' && row.lease_owner === workerId;
  }

  public async releaseLease(jobId: string, workerId: string): Promise<void> {
    await this.database.query(
      `UPDATE relay_jobs SET lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
       WHERE id = $1 AND lease_owner = $2`, [jobId, workerId]
    );
  }

  public async append(jobId: string, event: RelayEventWithoutSequence): Promise<RelayEvent | undefined> {
    const safeEvent = relayEventWithoutSequenceSchema.parse(event);
    return this.database.transaction(async (client) => {
      const result = await client.query<JobRow>(`SELECT ${jobColumns()} FROM relay_jobs WHERE id = $1 FOR UPDATE`, [jobId]);
      const row = result.rows[0];
      if (row === undefined) return undefined;
      return this.appendInTransaction(client, row, safeEvent);
    });
  }

  public async terminal(jobId: string, status: TerminalStatus, error?: SafeRelayError): Promise<RelayEvent | undefined> {
    return this.append(jobId, error === undefined
      ? { type: 'terminal', status }
      : { type: 'terminal', status, code: error.code, retryable: error.retryable });
  }

  public async recoverExpiredLeases(limit = 20): Promise<number> {
    return this.database.transaction(async (client) => {
      const result = await client.query<JobRow>(
        `SELECT ${jobColumns()} FROM relay_jobs
         WHERE state = 'running' AND lease_expires_at < now()
         ORDER BY lease_expires_at ASC FOR UPDATE SKIP LOCKED LIMIT $1`, [limit]
      );
      for (const row of result.rows) {
        const action = leaseRecoveryAction(row.upstream_started_at, new Date(), this.jobMaxMs);
        if (action === 'requeue_unstarted') {
          await client.query(
            `UPDATE relay_jobs SET state = 'queued', lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
             WHERE id = $1 AND state = 'running'`, [row.id]
          );
          continue;
        }
        if (action === 'hold_observation') {
          await client.query(
            `UPDATE relay_jobs SET lease_owner = NULL,
             lease_expires_at = now() + ($2::bigint * interval '1 millisecond'), updated_at = now()
             WHERE id = $1 AND state = 'running'`, [row.id, this.leaseMs]
          );
          continue;
        }
        const status: TerminalStatus = row.cancel_requested_at === null ? 'failed' : 'cancelled';
        const error = status === 'failed' ? { code: 'job_timeout' as const, retryable: true } : { code: 'cancelled' as const, retryable: false };
        await this.appendInTransaction(client, row, { type: 'terminal', status, code: error.code, retryable: error.retryable });
      }
      return result.rows.length;
    });
  }

  public async reap(limit = 100): Promise<number> {
    return this.database.transaction(async (client) => {
      const candidates = await client.query<JobRow>(
        `SELECT ${jobColumns()} FROM relay_jobs
         WHERE expires_at <= now() OR (terminal_at IS NOT NULL AND acknowledged_at IS NOT NULL)
         ORDER BY expires_at ASC FOR UPDATE SKIP LOCKED LIMIT $1`, [limit]
      );
      const jobIds = candidates.rows.map((row) => row.id);
      const paths: ReapedUpload[] = [];
      if (jobIds.length > 0) {
        for (const row of candidates.rows) {
          if (!isTerminalState(row.state)) {
            await this.appendInTransaction(client, row, {
              type: 'terminal', status: 'failed', code: 'delivery_expired', retryable: false
            });
          }
        }
        const uploads = await client.query<ReapedUpload>(
          `SELECT id, mime_type, byte_size, path_ciphertext, path_nonce, path_tag, path_version
           FROM relay_uploads WHERE job_id = ANY($1::uuid[])`, [jobIds]
        );
        paths.push(...uploads.rows);
        await enqueueUploadCleanup(client, uploads.rows);
        await client.query('DELETE FROM relay_jobs WHERE id = ANY($1::uuid[])', [jobIds]);
      }
      const unbound = await client.query<ReapedUpload>(
        `SELECT id, mime_type, byte_size, path_ciphertext, path_nonce, path_tag, path_version
         FROM relay_uploads WHERE job_id IS NULL AND expires_at <= now() FOR UPDATE SKIP LOCKED LIMIT $1`, [limit]
      );
      if (unbound.rowCount !== 0) {
        paths.push(...unbound.rows);
        await enqueueUploadCleanup(client, unbound.rows);
        await client.query('DELETE FROM relay_uploads WHERE id = ANY($1::uuid[])', [unbound.rows.map((row) => row.id)]);
      }
      return paths.length;
    });
  }

  public async claimUploadCleanup(workerId: string, limit = 50): Promise<ReapedUpload[]> {
    const result = await this.database.query<ReapedUpload>(
      `WITH candidate AS (
        SELECT upload_id FROM relay_upload_cleanup
        WHERE next_attempt_at <= now() AND (lease_expires_at IS NULL OR lease_expires_at < now())
        ORDER BY next_attempt_at ASC FOR UPDATE SKIP LOCKED LIMIT $2
      )
      UPDATE relay_upload_cleanup cleanup SET lease_owner = $1,
        lease_expires_at = now() + interval '30 seconds', attempt_count = attempt_count + 1
      FROM candidate WHERE cleanup.upload_id = candidate.upload_id
      RETURNING cleanup.upload_id AS id, 'image/png'::varchar AS mime_type, 1 AS byte_size,
        cleanup.path_ciphertext, cleanup.path_nonce, cleanup.path_tag, cleanup.path_version`,
      [workerId, limit]
    );
    return result.rows;
  }

  public async completeUploadCleanup(uploadId: string, workerId: string): Promise<void> {
    await this.database.query('DELETE FROM relay_upload_cleanup WHERE upload_id = $1 AND lease_owner = $2', [uploadId, workerId]);
  }

  public async retryUploadCleanup(uploadId: string, workerId: string): Promise<void> {
    await this.database.query(
      `UPDATE relay_upload_cleanup SET lease_owner = NULL, lease_expires_at = NULL,
       next_attempt_at = now() + (LEAST(3600, POWER(2, attempt_count))::bigint * interval '1 second')
       WHERE upload_id = $1 AND lease_owner = $2`, [uploadId, workerId]
    );
  }

  private async findByTurn(userId: string, clientTurnId: string): Promise<JobRow | undefined> {
    const result = await this.database.query<JobRow>(
      `SELECT ${jobColumns()} FROM relay_jobs WHERE user_id = $1 AND client_turn_id = $2`, [userId, clientTurnId]
    );
    return result.rows[0];
  }

  private async assertUploadsAvailable(client: PoolClient, userId: string, uploadIds: readonly string[]): Promise<void> {
    if (uploadIds.length === 0) return;
    const result = await client.query<{ id: string }>(
      `SELECT id FROM relay_uploads WHERE user_id = $1 AND id = ANY($2::uuid[])
       AND job_id IS NULL AND expires_at > now() FOR UPDATE`, [userId, uploadIds]
    );
    if (result.rowCount !== uploadIds.length) throw new RelayHttpError(400, 'bad_request');
  }

  private async appendInTransaction(client: PoolClient, row: JobRow, event: RelayEventWithoutSequence): Promise<RelayEvent | undefined> {
    if (isTerminalState(row.state)) return undefined;
    const seq = row.last_sequence + 1;
    const full = relayEventSchema.parse({ seq, ...event });
    const encrypted = this.keyring.encrypt(JSON.stringify(full));
    await client.query(
      `INSERT INTO relay_job_events (job_id, seq, event_type, payload_ciphertext, payload_nonce, payload_tag, payload_version)
       VALUES ($1, $2, $3, $4, $5, $6, $7)`,
      [row.id, seq, full.type, encrypted.ciphertext, encrypted.nonce, encrypted.tag, encrypted.version]
    );
    const terminal = full.type === 'terminal';
    await client.query(
      `UPDATE relay_jobs SET last_sequence = $2,
         visible_output = visible_output OR $3,
         state = CASE WHEN $4 THEN $5::varchar ELSE state END,
         terminal_status = CASE WHEN $4 THEN $5::varchar ELSE terminal_status END,
         terminal_at = CASE WHEN $4 THEN now() ELSE terminal_at END,
         lease_owner = CASE WHEN $4 THEN NULL ELSE lease_owner END,
         lease_expires_at = CASE WHEN $4 THEN NULL ELSE lease_expires_at END,
         updated_at = now() WHERE id = $1`,
      [row.id, seq, full.type === 'text_delta' || full.type === 'reasoning_summary_delta', terminal, terminal ? full.status : null]
    );
    await client.query('SELECT pg_notify($1, $2)', ['relay_events', row.id]);
    return full;
  }

  private decryptSnapshot(row: JobRow): JobSnapshot {
    const bytes = this.keyring.decrypt(toEncrypted(row));
    try {
      const parsed: unknown = JSON.parse(bytes.toString('utf8'));
      if (!isJobSnapshot(parsed)) throw new Error('job_snapshot_invalid');
      return parsed;
    } finally {
      bytes.fill(0);
    }
  }

  private decryptEvent(row: EventRow): RelayEvent {
    const bytes = this.keyring.decrypt({
      ciphertext: row.payload_ciphertext,
      nonce: row.payload_nonce,
      tag: row.payload_tag,
      version: row.payload_version
    });
    try {
      return relayEventSchema.parse(JSON.parse(bytes.toString('utf8')));
    } finally {
      bytes.fill(0);
    }
  }
}

function jobColumns(prefix = 'relay_jobs'): string {
  return [
    'id', 'user_id', 'client_turn_id', 'profile_kind', 'profile_revision', 'payload_fingerprint',
    'request_ciphertext', 'request_nonce', 'request_tag', 'request_version', 'state', 'last_sequence',
    'visible_output', 'cancel_requested_at', 'lease_owner', 'lease_expires_at', 'upstream_started_at',
    'terminal_status', 'expires_at'
  ].map((column) => `${prefix}.${column}`).join(', ');
}

async function findByTurn(client: PoolClient, userId: string, clientTurnId: string): Promise<JobRow | undefined> {
  const result = await client.query<JobRow>(
    `SELECT ${jobColumns()} FROM relay_jobs WHERE user_id = $1 AND client_turn_id = $2`, [userId, clientTurnId]
  );
  return result.rows[0];
}

async function enqueueUploadCleanup(client: PoolClient, uploads: readonly ReapedUpload[]): Promise<void> {
  for (const upload of uploads) {
    await client.query(
      `INSERT INTO relay_upload_cleanup (upload_id, path_ciphertext, path_nonce, path_tag, path_version)
       VALUES ($1, $2, $3, $4, $5) ON CONFLICT (upload_id) DO NOTHING`,
      [upload.id, upload.path_ciphertext, upload.path_nonce, upload.path_tag, upload.path_version]
    );
  }
}

function descriptor(row: JobRow): JobDescriptor {
  return {
    id: row.id,
    state: row.state,
    lastSequence: row.last_sequence,
    profileRevision: row.profile_revision,
    ...(row.terminal_status === null ? {} : { terminalStatus: row.terminal_status })
  };
}

function matchExisting(row: JobRow, fingerprint: string): JobDescriptor {
  if (!equalFingerprint(row.payload_fingerprint, fingerprint)) throw new RelayHttpError(409, 'conflict');
  return descriptor(row);
}

function fingerprintPayload(input: CreateJobInput): string {
  return JSON.stringify({
    profileKind: input.profileKind,
    history: input.history,
    input: input.input,
    uploadIds: [...input.uploadIds].sort()
  });
}

function toEncrypted(row: JobRow): EncryptedValue {
  return {
    ciphertext: row.request_ciphertext,
    nonce: row.request_nonce,
    tag: row.request_tag,
    version: row.request_version
  };
}

function isJobSnapshot(value: unknown): value is JobSnapshot {
  if (typeof value !== 'object' || value === null) return false;
  const candidate = value as Partial<JobSnapshot>;
  return typeof candidate.input === 'string' && Array.isArray(candidate.history) && Array.isArray(candidate.uploadIds)
    && typeof candidate.profile === 'object' && candidate.profile !== null && typeof candidate.profile.apiKey === 'string';
}
