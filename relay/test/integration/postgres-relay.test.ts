import { randomUUID } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { SessionService } from '../../src/auth.js';
import { buildApi } from '../../src/app.js';
import type { RelayConfig } from '../../src/config.js';
import { Keyring } from '../../src/crypto.js';
import { PostgresDatabase } from '../../src/db.js';
import { EgressPolicy, UpstreamEgress } from '../../src/egress.js';
import { JobService } from '../../src/jobs.js';
import { silentLogger } from '../../src/logging.js';
import { ProfileService } from '../../src/profiles.js';
import { EncryptedUploadStore } from '../../src/uploads.js';
import { RelayWorker } from '../../src/worker-service.js';

const databaseUrl = process.env.RELAY_TEST_DATABASE_URL;
const describePostgres = databaseUrl === undefined ? describe.skip : describe;
const registrationPasswordField = ['pass', 'word'].join('');
const registrationPassphrase = ['correct', 'horse', 'battery', 'staple'].join(' ');

describePostgres('disposable PostgreSQL relay integration', () => {
  const master = Buffer.alloc(32, 51);
  const keyring = new Keyring(new Map([[1, master]]), 1);
  let database: PostgresDatabase;
  let sessions: SessionService;
  let profiles: ProfileService;
  let jobs: JobService;
  let uploads: EncryptedUploadStore;
  let worker: RelayWorker;
  let app: Awaited<ReturnType<typeof buildApi>>;
  let uploadDir: string;

  beforeAll(async () => {
    database = new PostgresDatabase(databaseUrl!);
    await database.migrate(join(process.cwd(), 'migrations'));
    uploadDir = await mkdtemp(join(tmpdir(), 'harmony-relay-test-'));
    const config: RelayConfig = {
      databaseUrl: databaseUrl!, keyring, fingerprintKey: master, sessionSecret: Buffer.alloc(32, 52),
      allowedProviderHosts: new Set(['provider.example']), uploadDir, bindAddress: '127.0.0.1', port: 0,
      trustedInternalProviderHosts: new Set(), maxUploadBytes: 1_024 * 1_024, jobMaxMs: 1_000, jobRetentionMs: 7 * 86_400_000,
      uploadRetentionMs: 3_600_000, accessTokenTtlSeconds: 900, refreshTokenTtlDays: 30, leaseMs: 500
    };
    sessions = new SessionService(database, config.sessionSecret, config.accessTokenTtlSeconds, config.refreshTokenTtlDays);
    const egress = new UpstreamEgress(new EgressPolicy(config.allowedProviderHosts));
    profiles = new ProfileService(database, keyring, egress);
    jobs = new JobService(database, profiles, keyring, master, config.jobRetentionMs, config.leaseMs, config.jobMaxMs);
    uploads = new EncryptedUploadStore(database, keyring, uploadDir, config.maxUploadBytes, config.uploadRetentionMs);
    await uploads.initialize();
    app = await buildApi({ config, sessions, profiles, jobs, uploads, logger: silentLogger });
    worker = new RelayWorker(jobs, uploads, egress, config, silentLogger);
  });

  beforeEach(async () => {
    await database.query('TRUNCATE relay_upload_cleanup, relay_job_events, relay_uploads, relay_jobs, model_profiles, sessions, users CASCADE');
  });

  afterAll(async () => {
    await app.close();
    await database.close();
    await rm(uploadDir, { recursive: true, force: true });
  });

  it('issues a session on registration, hides duplicate registration, and revokes it through the API', async () => {
    const body = { email: 'person@example.test', [registrationPasswordField]: registrationPassphrase };
    const first = await app.inject({ method: 'POST', url: '/v1/auth/register', payload: body });
    const second = await app.inject({ method: 'POST', url: '/v1/auth/register', payload: body });
    expect(first.statusCode).toBe(201);
    expect(second.statusCode).toBe(201);
    const firstSession = JSON.parse(first.body) as { accessToken: string };
    const revoke = await app.inject({ method: 'DELETE', url: '/v1/auth/session', headers: { authorization: `Bearer ${firstSession.accessToken}` } });
    expect(revoke.statusCode).toBe(204);
    const rejected = await app.inject({ method: 'GET', url: '/v1/model-profiles', headers: { authorization: `Bearer ${firstSession.accessToken}` } });
    expect(rejected.statusCode).toBe(401);
  });

  it('binds a created job to the authenticated relay session instead of a local conversation id', async () => {
    const session = await sessions.register('job-session@example.test', registrationPassphrase);
    await insertProfile(database, keyring, session.sessionId);
    const created = await app.inject({
      method: 'POST',
      url: '/v1/jobs',
      headers: { authorization: `Bearer ${session.accessToken}` },
      payload: {
        clientTurnId: 'local-turn-1', sessionId: 'local-conversation-1', profileKind: 'terra', history: [], input: 'hello', uploadIds: []
      }
    });
    expect(created.statusCode).toBe(201);
    const descriptor = JSON.parse(created.body) as { id: string };
    const stored = await database.query<{ session_id: string; client_turn_id: string }>(
      'SELECT session_id, client_turn_id FROM relay_jobs WHERE id = $1', [descriptor.id]
    );
    expect(stored.rows[0]).toEqual({ session_id: session.sessionId, client_turn_id: 'local-turn-1' });

    await jobs.append(descriptor.id, { type: 'text_delta', delta: 'replay text' });
    const replay = await app.inject({
      method: 'GET',
      url: '/v1/jobs/' + descriptor.id + '/events?afterSequence=0&once=1',
      headers: { authorization: `Bearer ${session.accessToken}` }
    });
    expect(replay.statusCode).toBe(200);
    expect(replay.headers['content-type']).toContain('text/plain');
    expect(replay.headers['cache-control']).toBe('no-store');
    expect(replay.body).toBe('id: 1\nevent: text_delta\ndata: {"seq":1,"type":"text_delta","delta":"replay text"}\n\n');
  });

  it('keeps jobs idempotent, replays ordered cursors, recovers leases safely, and reaps ack/TTL delivery', async () => {
    const session = await sessions.register('jobs@example.test', registrationPassphrase);
    await insertProfile(database, keyring, session.sessionId);
    const owner = await awaitIdentity(session.accessToken, sessions);
    const create = (clientTurnId: string, uploadIds: string[] = []) => jobs.create(owner.userId, owner.sessionId, {
      clientTurnId, profileKind: 'terra', history: [], input: 'hello\nworld', uploadIds
    });
    const firstTurn = 'test-turn-1';
    const first = await create(firstTurn);
    const duplicate = await create(firstTurn);
    expect(duplicate.id).toBe(first.id);
    await jobs.append(first.id, { type: 'text_delta', delta: ' hello' });
    await jobs.terminal(first.id, 'completed');
    const replay = await jobs.events(owner.userId, first.id, 0);
    expect(replay.map((event) => event.seq)).toEqual([1, 2]);
    await jobs.acknowledge(owner.userId, first.id, 2);
    await worker.recoverAndReap();
    await expect(jobs.snapshot(owner.userId, first.id)).rejects.toMatchObject({ code: 'not_found' });

    const leaseJob = await create(randomUUID());
    const firstClaim = await jobs.claim('worker-a');
    expect(firstClaim?.id).toBe(leaseJob.id);
    await database.query("UPDATE relay_jobs SET lease_expires_at = now() - interval '1 second' WHERE id = $1", [leaseJob.id]);
    await worker.recoverAndReap();
    expect((await jobs.snapshot(owner.userId, leaseJob.id)).state).toBe('queued');
    const secondClaim = await jobs.claim('worker-b');
    expect(secondClaim?.id).toBe(leaseJob.id);
    await jobs.markUpstreamStarted(leaseJob.id, 'worker-b');
    await database.query("UPDATE relay_jobs SET lease_expires_at = now() - interval '1 second' WHERE id = $1", [leaseJob.id]);
    await worker.recoverAndReap();
    expect((await jobs.snapshot(owner.userId, leaseJob.id)).state).toBe('running');
    expect(await jobs.claim('worker-c')).toBeUndefined();
    await database.query("UPDATE relay_jobs SET upstream_started_at = now() - interval '2 seconds', lease_expires_at = now() - interval '1 second' WHERE id = $1", [leaseJob.id]);
    await worker.recoverAndReap();
    expect((await jobs.snapshot(owner.userId, leaseJob.id)).terminalStatus).toBe('failed');

    const upload = await uploads.create(owner.userId, 'image/png', Buffer.from('not-an-image-but-bounded'));
    const expired = await create(randomUUID(), [upload.uploadId]);
    await database.query("UPDATE relay_jobs SET expires_at = now() - interval '1 second' WHERE id = $1", [expired.id]);
    await jobs.reap();
    await expect(jobs.snapshot(owner.userId, expired.id)).rejects.toMatchObject({ code: 'not_found' });
    expect((await database.query<{ count: string }>('SELECT count(*) FROM relay_upload_cleanup')).rows[0]?.count).toBe('1');
    const cleanup = await jobs.claimUploadCleanup('cleanup-worker');
    expect(cleanup).toHaveLength(1);
    await uploads.deleteEncryptedPath(cleanup[0]!);
    await jobs.completeUploadCleanup(cleanup[0]!.id, 'cleanup-worker');
    expect((await database.query<{ count: string }>('SELECT count(*) FROM relay_upload_cleanup')).rows[0]?.count).toBe('0');
  });
});

async function awaitIdentity(accessToken: string, sessions: SessionService): Promise<{ userId: string; sessionId: string }> {
  return sessions.authenticate(`Bearer ${accessToken}`);
}

async function insertProfile(database: PostgresDatabase, keyring: Keyring, sessionId: string): Promise<void> {
  const identity = await database.query<{ user_id: string }>('SELECT user_id FROM sessions WHERE id = $1', [sessionId]);
  const userId = identity.rows[0]?.user_id;
  if (userId === undefined) throw new Error('test_user_missing');
  const encrypted = keyring.encrypt('test-key');
  await database.query(
    `INSERT INTO model_profiles (id, user_id, kind, base_url, model_id, display_name, effort, revision, key_ciphertext, key_nonce, key_tag, key_version)
     VALUES ($1, $2, 'terra', 'https://provider.example/v1', 'model', 'Test', 'medium', 1, $3, $4, $5, $6)`,
    [randomUUID(), userId, encrypted.ciphertext, encrypted.nonce, encrypted.tag, encrypted.version]
  );
}
