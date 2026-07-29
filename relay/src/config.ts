import { resolve } from 'node:path';
import { Keyring } from './crypto.js';

export type RelayConfig = {
  databaseUrl: string;
  keyring: Keyring;
  fingerprintKey: Buffer;
  sessionSecret: Buffer;
  allowedProviderHosts: ReadonlySet<string>;
  trustedInternalProviderHosts: ReadonlySet<string>;
  uploadDir: string;
  bindAddress: string;
  port: number;
  maxUploadBytes: number;
  jobMaxMs: number;
  jobRetentionMs: number;
  uploadRetentionMs: number;
  accessTokenTtlSeconds: number;
  refreshTokenTtlDays: number;
  leaseMs: number;
};

function required(name: string, source: NodeJS.ProcessEnv): string {
  const value = source[name]?.trim();
  if (value === undefined || value.length === 0) {
    throw new Error(`missing_${name.toLowerCase()}`);
  }
  return value;
}

function numberInRange(name: string, source: NodeJS.ProcessEnv, fallback: number, min: number, max: number): number {
  const raw = source[name];
  if (raw === undefined) return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < min || value > max) throw new Error(`invalid_${name.toLowerCase()}`);
  return value;
}

function base64Key(name: string, value: string): Buffer {
  const decoded = Buffer.from(value, 'base64');
  if (decoded.length !== 32 || decoded.toString('base64') !== value) {
    throw new Error(`invalid_${name.toLowerCase()}`);
  }
  return decoded;
}

function optionalHosts(name: string, source: NodeJS.ProcessEnv): Set<string> {
  const raw = source[name]?.trim();
  if (raw === undefined || raw.length === 0) return new Set();
  const hosts = raw.split(',').map((host) => host.trim().toLowerCase());
  if (hosts.some((host) => !/^[a-z0-9.-]+$/.test(host))) throw new Error(`invalid_${name.toLowerCase()}`);
  return new Set(hosts);
}

function parseKeyring(source: NodeJS.ProcessEnv): { keyring: Keyring; active: Buffer } {
  const seen = new Map<number, Buffer>();
  for (const item of required('RELAY_MASTER_KEYS', source).split(',')) {
    const [versionText, keyText, extra] = item.trim().split(':');
    const version = Number(versionText);
    if (extra !== undefined || keyText === undefined || !Number.isInteger(version) || version <= 0 || seen.has(version)) {
      throw new Error('invalid_relay_master_keys');
    }
    seen.set(version, base64Key('RELAY_MASTER_KEYS', keyText));
  }
  const activeVersion = Math.max(...seen.keys());
  const active = seen.get(activeVersion);
  if (active === undefined) throw new Error('invalid_relay_master_keys');
  return { keyring: new Keyring(seen, activeVersion), active };
}

export function loadConfig(source: NodeJS.ProcessEnv = process.env): RelayConfig {
  const { keyring, active } = parseKeyring(source);
  const hosts = required('RELAY_ALLOWED_PROVIDER_HOSTS', source).split(',').map((host) => host.trim().toLowerCase());
  if (hosts.length === 0 || hosts.some((host) => !/^[a-z0-9.-]+$/.test(host))) {
    throw new Error('invalid_relay_allowed_provider_hosts');
  }
  const allowedProviderHosts = new Set(hosts);
  const trustedInternalProviderHosts = optionalHosts('RELAY_TRUSTED_INTERNAL_PROVIDER_HOSTS', source);
  if ([...trustedInternalProviderHosts].some((host) => !allowedProviderHosts.has(host))) {
    throw new Error('invalid_relay_trusted_internal_provider_hosts');
  }
  const retentionDays = numberInRange('RELAY_JOB_RETENTION_DAYS', source, 7, 1, 7);
  return {
    databaseUrl: required('DATABASE_URL', source),
    keyring,
    fingerprintKey: active,
    sessionSecret: base64Key('RELAY_SESSION_SECRET', required('RELAY_SESSION_SECRET', source)),
    allowedProviderHosts,
    trustedInternalProviderHosts,
    uploadDir: resolve(source.RELAY_UPLOAD_DIR?.trim() || './uploads'),
    bindAddress: source.RELAY_BIND_ADDRESS?.trim() || '127.0.0.1',
    port: numberInRange('RELAY_PORT', source, 8080, 1, 65_535),
    maxUploadBytes: numberInRange('RELAY_MAX_UPLOAD_BYTES', source, 5 * 1024 * 1024, 1_024, 10 * 1024 * 1024),
    jobMaxMs: numberInRange('RELAY_JOB_MAX_MS', source, 30 * 60 * 1_000, 60_000, 60 * 60 * 1_000),
    jobRetentionMs: retentionDays * 24 * 60 * 60 * 1_000,
    uploadRetentionMs: numberInRange('RELAY_UPLOAD_RETENTION_MS', source, 24 * 60 * 60 * 1_000, 60_000, 7 * 24 * 60 * 60 * 1_000),
    accessTokenTtlSeconds: numberInRange('RELAY_ACCESS_TOKEN_TTL_SECONDS', source, 900, 60, 3_600),
    refreshTokenTtlDays: numberInRange('RELAY_REFRESH_TOKEN_TTL_DAYS', source, 30, 1, 90),
    leaseMs: numberInRange('RELAY_LEASE_MS', source, 30_000, 5_000, 120_000)
  };
}
