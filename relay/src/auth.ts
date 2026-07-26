import { createHmac, timingSafeEqual } from 'node:crypto';
import argon2 from 'argon2';
import type { PoolClient } from 'pg';
import type { SessionResponse } from './contracts.js';
import { RelayHttpError } from './errors.js';
import { hashOpaqueToken, randomOpaqueToken } from './crypto.js';
import type { PostgresDatabase } from './db.js';

type AccessClaims = { sub: string; sid: string; exp: number };

type UserRow = {
  id: string;
  password_hash: string;
  disabled_at: Date | null;
};

type SessionRow = {
  id: string;
  user_id: string;
  expires_at: Date;
  revoked_at: Date | null;
  disabled_at: Date | null;
};

type LoginRate = { attempts: number[] };

export class AccountRateLimiter {
  private readonly attempts = new Map<string, LoginRate>();

  public assertAllowed(email: string): void {
    const now = Date.now();
    const current = this.attempts.get(email) ?? { attempts: [] };
    current.attempts = current.attempts.filter((time) => now - time < 60_000);
    if (current.attempts.length >= 10) throw new RelayHttpError(429, 'rate_limited');
    current.attempts.push(now);
    this.attempts.set(email, current);
  }
}

export class SessionService {
  public constructor(
    private readonly database: PostgresDatabase,
    private readonly sessionSecret: Buffer,
    private readonly accessTokenTtlSeconds: number,
    private readonly refreshTokenTtlDays: number,
    private readonly rateLimiter = new AccountRateLimiter()
  ) {}

  public async register(email: string, password: string, deviceId?: string): Promise<SessionResponse> {
    const normalized = normalizeEmail(email);
    this.rateLimiter.assertAllowed(normalized);
    const passwordHash = await argon2.hash(password, {
      type: argon2.argon2id,
      memoryCost: 19_456,
      timeCost: 2,
      parallelism: 1
    });
    try {
      return await this.database.transaction(async (client) => {
        const userId = crypto.randomUUID();
        await client.query(
          'INSERT INTO users (id, email_normalized, password_hash) VALUES ($1, $2, $3)',
          [userId, normalized, passwordHash]
        );
        return this.createSession(client, userId, deviceId);
      });
    } catch (error: unknown) {
      if (isUniqueViolation(error)) {
        // A duplicate registration takes the ordinary credential-verification
        // path. This never exposes an "email already exists" response; a user
        // who knows the existing password simply receives a rotated session.
        return this.login(normalized, password, deviceId);
      }
      throw error;
    }
  }

  public async login(email: string, password: string, deviceId?: string): Promise<SessionResponse> {
    const normalized = normalizeEmail(email);
    this.rateLimiter.assertAllowed(normalized);
    const found = await this.database.query<UserRow>(
      'SELECT id, password_hash, disabled_at FROM users WHERE email_normalized = $1', [normalized]
    );
    const user = found.rows[0];
    const validPassword = user === undefined
      ? await balancedPasswordWork(password)
      : await argon2.verify(user.password_hash, password);
    if (user === undefined || user.disabled_at !== null || !validPassword) {
      throw new RelayHttpError(401, 'invalid_credentials');
    }
    return this.database.transaction((client) => this.createSession(client, user.id, deviceId));
  }

  public async refresh(refreshToken: string, deviceId?: string): Promise<SessionResponse> {
    const tokenHash = hashOpaqueToken(refreshToken);
    return this.database.transaction(async (client) => {
      const result = await client.query<SessionRow>(
        `SELECT s.id, s.user_id, s.expires_at, s.revoked_at, u.disabled_at
         FROM sessions s JOIN users u ON u.id = s.user_id
         WHERE s.refresh_token_hash = $1 FOR UPDATE`, [tokenHash]
      );
      const current = result.rows[0];
      if (current === undefined || current.revoked_at !== null || current.disabled_at !== null || current.expires_at <= new Date()) {
        throw new RelayHttpError(401, 'authentication_required');
      }
      const replacement = await this.createSession(client, current.user_id, deviceId);
      await client.query('UPDATE sessions SET revoked_at = now(), replaced_by = $2, last_used_at = now() WHERE id = $1', [current.id, replacement.sessionId]);
      return replacement;
    });
  }

  public async authenticate(authorization?: string): Promise<{ userId: string; sessionId: string }> {
    const token = authorization?.match(/^Bearer ([A-Za-z0-9._-]{20,4096})$/)?.[1];
    if (token === undefined) throw new RelayHttpError(401, 'authentication_required');
    const claims = this.verifyAccessToken(token);
    if (claims === undefined) throw new RelayHttpError(401, 'authentication_required');
    const session = await this.database.query<SessionRow>(
      `SELECT s.id, s.user_id, s.expires_at, s.revoked_at, u.disabled_at
       FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.id = $1 AND s.user_id = $2`,
      [claims.sid, claims.sub]
    );
    const row = session.rows[0];
    if (row === undefined || row.revoked_at !== null || row.disabled_at !== null || row.expires_at <= new Date()) {
      throw new RelayHttpError(401, 'authentication_required');
    }
    return { userId: row.user_id, sessionId: row.id };
  }

  public async revoke(sessionId: string, userId: string): Promise<void> {
    await this.database.query('UPDATE sessions SET revoked_at = COALESCE(revoked_at, now()) WHERE id = $1 AND user_id = $2', [sessionId, userId]);
  }

  private async createSession(client: PoolClient, userId: string, deviceId?: string): Promise<SessionResponse> {
    const sessionId = crypto.randomUUID();
    const refreshToken = randomOpaqueToken();
    const expiresAt = new Date(Date.now() + this.refreshTokenTtlDays * 86_400_000);
    await client.query(
      `INSERT INTO sessions (id, user_id, refresh_token_hash, device_id, expires_at)
       VALUES ($1, $2, $3, $4, $5)`,
      [sessionId, userId, hashOpaqueToken(refreshToken), deviceId?.slice(0, 128) ?? null, expiresAt]
    );
    const accessExpiry = new Date(Date.now() + this.accessTokenTtlSeconds * 1_000);
    return {
      accessToken: this.signAccessToken({ sub: userId, sid: sessionId, exp: Math.floor(accessExpiry.getTime() / 1_000) }),
      refreshToken,
      accessTokenExpiresAt: accessExpiry.getTime(),
      sessionId
    };
  }

  private signAccessToken(claims: AccessClaims): string {
    const body = Buffer.from(JSON.stringify(claims)).toString('base64url');
    const signature = createHmac('sha256', this.sessionSecret).update(body).digest('base64url');
    return `${body}.${signature}`;
  }

  private verifyAccessToken(token: string): AccessClaims | undefined {
    const [body, signature, extra] = token.split('.');
    if (body === undefined || signature === undefined || extra !== undefined) return undefined;
    const expected = createHmac('sha256', this.sessionSecret).update(body).digest('base64url');
    const actualBuffer = Buffer.from(signature);
    const expectedBuffer = Buffer.from(expected);
    if (actualBuffer.length !== expectedBuffer.length || !timingSafeEqual(actualBuffer, expectedBuffer)) return undefined;
    try {
      const parsed: unknown = JSON.parse(Buffer.from(body, 'base64url').toString('utf8'));
      if (!isClaims(parsed) || parsed.exp <= Math.floor(Date.now() / 1_000)) return undefined;
      return parsed;
    } catch {
      return undefined;
    }
  }
}

async function balancedPasswordWork(password: string): Promise<false> {
  // Argon2id work on an absent account narrows the timing difference without
  // retaining a fake password hash or provider-visible account detail.
  await argon2.hash(password, { type: argon2.argon2id, memoryCost: 19_456, timeCost: 2, parallelism: 1 });
  return false;
}

function normalizeEmail(email: string): string {
  const normalized = email.trim().toLowerCase();
  if (normalized.length === 0 || normalized.length > 254) throw new RelayHttpError(400, 'bad_request');
  return normalized;
}

function isClaims(value: unknown): value is AccessClaims {
  if (typeof value !== 'object' || value === null) return false;
  const candidate = value as Record<string, unknown>;
  return typeof candidate.sub === 'string' && /^[0-9a-f-]{36}$/i.test(candidate.sub)
    && typeof candidate.sid === 'string' && /^[0-9a-f-]{36}$/i.test(candidate.sid)
    && typeof candidate.exp === 'number' && Number.isSafeInteger(candidate.exp);
}

function isUniqueViolation(error: unknown): boolean {
  return typeof error === 'object' && error !== null && (error as { code?: unknown }).code === '23505';
}
