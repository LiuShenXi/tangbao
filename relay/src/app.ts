import Fastify, { type FastifyInstance, type FastifyRequest } from 'fastify';
import rateLimit from '@fastify/rate-limit';
import type { RelayConfig } from './config.js';
import {
  ackInputSchema, createJobInputSchema, loginInputSchema, modelKindSchema, parseBody,
  profileInputSchema, refreshInputSchema, registerInputSchema
} from './contracts.js';
import { RelayHttpError, safeErrorCode } from './errors.js';
import type { JobService } from './jobs.js';
import type { SafeLogger } from './logging.js';
import type { ProfileService } from './profiles.js';
import type { SessionService } from './auth.js';
import type { EncryptedUploadStore } from './uploads.js';
import type { RelayEvent } from './contracts.js';

export type RelayDependencies = {
  config: RelayConfig;
  sessions: SessionService;
  profiles: ProfileService;
  jobs: JobService;
  uploads: EncryptedUploadStore;
  logger: SafeLogger;
};

export async function buildApi(dependencies: RelayDependencies): Promise<FastifyInstance> {
  const app = Fastify({
    bodyLimit: dependencies.config.maxUploadBytes,
    trustProxy: false,
    logger: false
  });
  await app.register(rateLimit, {
    global: false,
    errorResponseBuilder: () => ({ error: { code: 'rate_limited' } })
  });
  app.addContentTypeParser(/^image\/(png|jpeg|webp)(?:;.*)?$/i, { parseAs: 'buffer', bodyLimit: dependencies.config.maxUploadBytes }, (_request, body, done) => {
    done(null, body);
  });

  app.setErrorHandler((error, _request, reply) => {
    const statusCode = error instanceof RelayHttpError ? error.statusCode : hasStatusCode(error, 413) ? 413 : 500;
    const code = error instanceof RelayHttpError ? error.code : statusCode === 413 ? 'payload_too_large' : safeErrorCode(error);
    reply.status(statusCode).send({ error: { code } });
  });

  app.post('/v1/auth/register', { config: { rateLimit: { max: 5, timeWindow: '1 minute' } } }, async (request, reply) => {
    const input = parseBody(registerInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    const session = await dependencies.sessions.register(input.email, input.password, deviceId(request));
    reply.status(201).send(session);
  });

  app.post('/v1/auth/login', { config: { rateLimit: { max: 10, timeWindow: '1 minute' } } }, async (request) => {
    const input = parseBody(loginInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    return dependencies.sessions.login(input.email, input.password, deviceId(request));
  });

  app.post('/v1/auth/refresh', { config: { rateLimit: { max: 20, timeWindow: '1 minute' } } }, async (request) => {
    const input = parseBody(refreshInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    return dependencies.sessions.refresh(input.refreshToken, deviceId(request));
  });

  app.delete('/v1/auth/session', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    await dependencies.sessions.revoke(identity.sessionId, identity.userId);
    reply.status(204).send();
  });

  app.get('/v1/model-profiles', async (request) => {
    const identity = await authenticated(dependencies.sessions, request);
    return { profiles: await dependencies.profiles.list(identity.userId) };
  });

  app.put('/v1/model-profiles/:kind', async (request) => {
    const identity = await authenticated(dependencies.sessions, request);
    const kind = parseKind(request.params);
    const input = parseBody(profileInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    return { profile: await dependencies.profiles.put(identity.userId, kind, input) };
  });

  app.post('/v1/model-profiles/:kind/test', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    const kind = parseKind(request.params);
    const input = parseBody(profileInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    await dependencies.profiles.validate(identity.userId, kind, input);
    reply.status(204).send();
  });

  app.delete('/v1/model-profiles/:kind', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    await dependencies.profiles.remove(identity.userId, parseKind(request.params));
    reply.status(204).send();
  });

  app.post('/v1/uploads', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    const mimeType = request.headers['content-type']?.split(';')[0]?.toLowerCase();
    if (mimeType !== 'image/png' && mimeType !== 'image/jpeg' && mimeType !== 'image/webp') {
      throw new RelayHttpError(415, 'unsupported_media_type');
    }
    if (!Buffer.isBuffer(request.body)) throw new RelayHttpError(400, 'bad_request');
    try {
      const upload = await dependencies.uploads.create(identity.userId, mimeType, request.body);
      reply.status(201).send(upload);
    } catch (error) {
      if (error instanceof Error && error.message === 'upload_invalid') throw new RelayHttpError(413, 'payload_too_large');
      throw error;
    }
  });

  app.post('/v1/jobs', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    const input = parseBody(createJobInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    const job = await dependencies.jobs.create(identity.userId, identity.sessionId, { ...input, uploadIds: input.uploadIds ?? [] });
    reply.status(201).send(job);
  });

  app.get('/v1/jobs/:id', async (request) => {
    const identity = await authenticated(dependencies.sessions, request);
    return dependencies.jobs.snapshot(identity.userId, parseId(request.params));
  });

  app.get('/v1/jobs/:id/events', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    const jobId = parseId(request.params);
    let cursor = parseAfterSequence(request.query, request.headers['last-event-id']);
    await dependencies.jobs.snapshot(identity.userId, jobId);
    if (parseOnce(request.query)) {
      const events = await dependencies.jobs.events(identity.userId, jobId, cursor);
      reply
        .header('cache-control', 'no-store')
        .header('x-accel-buffering', 'no')
        // The bounded mobile replay response is complete rather than a live
        // event stream. `text/plain` keeps API-24 NetworkKit on its reliable
        // string-result path; the client still applies the exact same SSE
        // framing decoder before any event reaches application state.
        .type('text/plain; charset=utf-8')
        .send(events.map((event) => sseEvent(event)).join(''));
      return;
    }
    reply.hijack();
    const raw = reply.raw;
    raw.writeHead(200, {
      'cache-control': 'no-cache, no-transform',
      connection: 'keep-alive',
      'content-type': 'text/event-stream; charset=utf-8',
      'x-accel-buffering': 'no'
    });
    let closed = false;
    raw.once('close', () => { closed = true; });
    let lastHeartbeat = Date.now();
    while (!closed) {
      const events = await dependencies.jobs.events(identity.userId, jobId, cursor);
      for (const event of events) {
        raw.write(sseEvent(event));
        cursor = event.seq;
      }
      const job = await dependencies.jobs.snapshot(identity.userId, jobId);
      if (job.terminalStatus !== undefined && cursor >= job.lastSequence) {
        raw.end();
        return;
      }
      if (Date.now() - lastHeartbeat >= 15_000) {
        raw.write(': heartbeat\n\n');
        lastHeartbeat = Date.now();
      }
      await delay(250);
    }
  });

  app.post('/v1/jobs/:id/ack', async (request, reply) => {
    const identity = await authenticated(dependencies.sessions, request);
    const input = parseBody(ackInputSchema, request.body);
    if (input === undefined) throw new RelayHttpError(400, 'bad_request');
    await dependencies.jobs.acknowledge(identity.userId, parseId(request.params), input.lastSequence);
    reply.status(204).send();
  });

  app.post('/v1/jobs/:id/cancel', async (request) => {
    const identity = await authenticated(dependencies.sessions, request);
    return dependencies.jobs.cancel(identity.userId, parseId(request.params));
  });

  return app;
}

async function authenticated(sessions: SessionService, request: FastifyRequest): Promise<{ userId: string; sessionId: string }> {
  return sessions.authenticate(request.headers.authorization);
}

function parseKind(value: unknown): 'terra' | 'sol' | 'grok' {
  const result = modelKindSchema.safeParse(isRecord(value) ? value.kind : undefined);
  if (!result.success) throw new RelayHttpError(400, 'bad_request');
  return result.data;
}

function parseId(value: unknown): string {
  const id = isRecord(value) ? value.id : undefined;
  if (typeof id !== 'string' || !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(id)) throw new RelayHttpError(400, 'bad_request');
  return id;
}

function parseAfterSequence(query: unknown, lastEventId: string | string[] | undefined): number {
  const candidate = isRecord(query) && typeof query.afterSequence === 'string'
    ? query.afterSequence
    : Array.isArray(lastEventId) ? lastEventId[0] : lastEventId;
  if (candidate === undefined) return 0;
  if (!/^(0|[1-9][0-9]{0,9})$/.test(candidate)) throw new RelayHttpError(400, 'bad_request');
  const value = Number(candidate);
  if (!Number.isSafeInteger(value) || value > 2_147_483_647) throw new RelayHttpError(400, 'bad_request');
  return value;
}

/** `once=1` is a bounded replay page for clients whose GET SSE callbacks are unreliable. */
function parseOnce(query: unknown): boolean {
  const candidate = isRecord(query) ? query.once : undefined;
  if (candidate === undefined) return false;
  if (candidate === '1') return true;
  throw new RelayHttpError(400, 'bad_request');
}

function sseEvent(event: RelayEvent): string {
  return `id: ${event.seq}\nevent: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`;
}

function deviceId(request: FastifyRequest): string | undefined {
  const value = request.headers['x-device-id'];
  if (typeof value !== 'string' || value.length === 0 || value.length > 128 || !hasNoControlCharacters(value)) return undefined;
  return value;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function hasNoControlCharacters(value: string): boolean {
  return [...value].every((character) => {
    const code = character.charCodeAt(0);
    return code > 31 && code !== 127;
  });
}

function hasStatusCode(value: unknown, statusCode: number): boolean {
  return typeof value === 'object' && value !== null && (value as { statusCode?: unknown }).statusCode === statusCode;
}

function delay(milliseconds: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}
