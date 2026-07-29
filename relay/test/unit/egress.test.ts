import { createServer } from 'node:http';
import { describe, expect, it } from 'vitest';
import { EgressPolicy, isPublicAddress, type DnsResolver, type EgressResponse, type VettedOrigin, UpstreamEgress } from '../../src/egress.js';

class TestableEgress extends UpstreamEgress {
  public directRequest(target: VettedOrigin, url: URL): Promise<EgressResponse> {
    return this.request(target, url, 'test-key');
  }
}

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

  it('uses an operator-configured internal host mapping only for its exact trusted allowed host', async () => {
    const policy = new EgressPolicy(
      new Set(['api.monasapi.com', 'provider.example']),
      new StubResolver({
        'api.monasapi.com': [{ address: '104.18.1.1', family: 4 }],
        'provider.example': [{ address: '93.184.216.34', family: 4 }]
      }),
      new Set(['api.monasapi.com']),
      new StubResolver({ 'api.monasapi.com': [{ address: '172.29.0.1', family: 4 }] })
    );
    await expect(policy.vetBaseUrl('https://api.monasapi.com/v1')).resolves.toEqual({
      baseUrl: 'https://api.monasapi.com/v1', hostname: 'api.monasapi.com', address: { address: '172.29.0.1', family: 4 }
    });
    await expect(policy.vetBaseUrl('https://provider.example/v1')).resolves.toEqual({
      baseUrl: 'https://provider.example/v1', hostname: 'provider.example', address: { address: '93.184.216.34', family: 4 }
    });
  });

  it('never treats loopback, metadata, or a non-gateway private address as a trusted same-host route', async () => {
    const unsafeAddresses: Array<{ address: string; family: 4 | 6 }> = [
      { address: '127.0.0.1', family: 4 },
      { address: '169.254.169.254', family: 4 },
      { address: '172.29.0.2', family: 4 },
      { address: '192.168.1.1', family: 4 },
      { address: '::1', family: 6 }
    ];
    for (const unsafeAddress of unsafeAddresses) {
      const policy = new EgressPolicy(
        new Set(['api.monasapi.com']),
        new StubResolver({ 'api.monasapi.com': [{ address: '93.184.216.34', family: 4 }] }),
        new Set(['api.monasapi.com']),
        new StubResolver({ 'api.monasapi.com': [unsafeAddress] })
      );
      await expect(policy.vetBaseUrl('https://api.monasapi.com/v1')).resolves.toMatchObject({
        address: { address: '93.184.216.34', family: 4 }
      });
    }
  });

  it('rejects a trusted host when neither its host mapping nor regular DNS provides a valid route', async () => {
    const policy = new EgressPolicy(
      new Set(['api.monasapi.com']),
      new StubResolver({ 'api.monasapi.com': [{ address: '10.0.0.1', family: 4 }] }),
      new Set(['api.monasapi.com']),
      new StubResolver({ 'api.monasapi.com': [{ address: '169.254.169.254', family: 4 }] })
    );
    await expect(policy.vetBaseUrl('https://api.monasapi.com/v1')).rejects.toMatchObject({ code: 'profile_invalid' });
  });

  it('connects through the vetted address when Undici requests all DNS records', async () => {
    const server = createServer((_request, response) => response.writeHead(204).end());
    await new Promise<void>((resolve, reject) => {
      const rejectStart = (error: Error) => reject(error);
      server.once('error', rejectStart);
      server.listen(0, '127.0.0.1', () => {
        server.off('error', rejectStart);
        resolve();
      });
    });
    try {
      const listening = server.address();
      if (listening === null || typeof listening === 'string') throw new Error('test_server_not_listening');
      const target: VettedOrigin = {
        baseUrl: `http://provider.example:${listening.port}`,
        hostname: 'provider.example',
        address: { address: '127.0.0.1', family: 4 }
      };
      const egress = new TestableEgress(new EgressPolicy(new Set()));
      const upstream = await egress.directRequest(target, new URL('models', `${target.baseUrl}/`));
      try {
        expect(upstream.response.status).toBe(204);
      } finally {
        await upstream.response.body?.cancel();
        await upstream.close();
      }
    } finally {
      await new Promise<void>((resolve, reject) => server.close((error) => error === undefined ? resolve() : reject(error)));
    }
  });

  it('identifies private and documentation networks before connection', () => {
    for (const address of ['127.0.0.1', '10.0.0.4', '100.64.0.1', '169.254.169.254', '192.168.1.1', '203.0.113.1', '::1', 'fc00::1', '2001:db8::1', '::127.0.0.1', '::192.168.1.1', '::ffff:10.0.0.1', '0:0:0:0:0:0:192.168.1.1']) {
      expect(isPublicAddress(address)).toBe(false);
    }
    expect(isPublicAddress('93.184.216.34')).toBe(true);
  });
});
