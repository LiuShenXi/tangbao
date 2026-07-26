import { describe, expect, it } from 'vitest';
import { EgressPolicy, isPublicAddress, type DnsResolver } from '../../src/egress.js';

class StubResolver implements DnsResolver {
  public constructor(private readonly entries: Record<string, Array<{ address: string; family: 4 | 6 }>>) {}
  public resolve(hostname: string): Promise<Array<{ address: string; family: 4 | 6 }>> {
    return Promise.resolve(this.entries[hostname] ?? []);
  }
}

describe('egress policy', () => {
  it('rejects non-public, mixed, unknown, and non-allowlisted targets', async () => {
    const policy = new EgressPolicy(new Set(['provider.example']), new StubResolver({
      'provider.example': [{ address: '93.184.216.34', family: 4 }],
      'mixed.example': [{ address: '93.184.216.34', family: 4 }, { address: '10.0.0.1', family: 4 }],
      'private.example': [{ address: '127.0.0.1', family: 4 }]
    }));
    await expect(policy.vetBaseUrl('http://provider.example/v1')).rejects.toMatchObject({ code: 'profile_invalid' });
    await expect(policy.vetBaseUrl('https://mixed.example/v1')).rejects.toMatchObject({ code: 'profile_invalid' });
    await expect(policy.vetBaseUrl('https://private.example/v1')).rejects.toMatchObject({ code: 'profile_invalid' });
    await expect(policy.vetBaseUrl('https://outside.example/v1')).rejects.toMatchObject({ code: 'profile_invalid' });
  });

  it('pins a vetted public address and canonical HTTPS path', async () => {
    const policy = new EgressPolicy(new Set(['provider.example']), new StubResolver({
      'provider.example': [{ address: '93.184.216.34', family: 4 }]
    }));
    await expect(policy.vetBaseUrl('https://provider.example/v1/')).resolves.toEqual({
      baseUrl: 'https://provider.example/v1', hostname: 'provider.example', address: { address: '93.184.216.34', family: 4 }
    });
  });

  it('identifies private and documentation networks before connection', () => {
    for (const address of ['127.0.0.1', '10.0.0.4', '100.64.0.1', '169.254.169.254', '192.168.1.1', '203.0.113.1', '::1', 'fc00::1', '2001:db8::1', '::127.0.0.1', '::192.168.1.1', '::ffff:10.0.0.1', '0:0:0:0:0:0:192.168.1.1']) {
      expect(isPublicAddress(address)).toBe(false);
    }
    expect(isPublicAddress('93.184.216.34')).toBe(true);
  });
});
