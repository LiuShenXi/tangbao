import { describe, expect, it } from 'vitest';
import { loadConfig } from '../../src/config.js';
import { Keyring, equalFingerprint, hmacFingerprint } from '../../src/crypto.js';

function environment(overrides: NodeJS.ProcessEnv = {}): NodeJS.ProcessEnv {
  const key = Buffer.alloc(32, 7).toString('base64');
  return {
    DATABASE_URL: 'postgres://relay@localhost:5432/relay',
    RELAY_MASTER_KEYS: `1:${key}`,
    RELAY_SESSION_SECRET: Buffer.alloc(32, 8).toString('base64'),
    RELAY_ALLOWED_PROVIDER_HOSTS: 'api.example.test',
    ...overrides
  };
}

describe('relay configuration and encryption', () => {
  it('requires strong independently supplied runtime secrets', () => {
    expect(() => loadConfig(environment({ RELAY_SESSION_SECRET: 'short' }))).toThrow('invalid_relay_session_secret');
    expect(() => loadConfig(environment({ RELAY_ALLOWED_PROVIDER_HOSTS: '' }))).toThrow('missing_relay_allowed_provider_hosts');
    expect(() => loadConfig(environment({ RELAY_JOB_RETENTION_DAYS: '8' }))).toThrow('invalid_relay_job_retention_days');
    expect(() => loadConfig(environment({ RELAY_TRUSTED_INTERNAL_PROVIDER_HOSTS: 'outside.example' }))).toThrow('invalid_relay_trusted_internal_provider_hosts');
  });

  it('allows only an explicit allowed-host subset for trusted internal routing', () => {
    expect(loadConfig(environment()).trustedInternalProviderHosts).toEqual(new Set());
    expect(loadConfig(environment({ RELAY_TRUSTED_INTERNAL_PROVIDER_HOSTS: 'api.example.test' })).trustedInternalProviderHosts)
      .toEqual(new Set(['api.example.test']));
  });

  it('keeps encrypted values decryptable only with their key version', () => {
    const ring = new Keyring(new Map([[1, Buffer.alloc(32, 2)], [2, Buffer.alloc(32, 3)]]), 2);
    const encrypted = ring.encrypt('user supplied key');
    expect(encrypted.version).toBe(2);
    expect(ring.decrypt(encrypted).toString('utf8')).toBe('user supplied key');
    expect(() => new Keyring(new Map([[1, Buffer.alloc(31)]]), 1)).toThrow('invalid_keyring');
  });

  it('uses keyed fingerprints for duplicate job comparisons', () => {
    const key = Buffer.alloc(32, 4);
    const first = hmacFingerprint(key, 'stable request');
    expect(equalFingerprint(first, hmacFingerprint(key, 'stable request'))).toBe(true);
    expect(equalFingerprint(first, hmacFingerprint(key, 'different request'))).toBe(false);
  });
});
