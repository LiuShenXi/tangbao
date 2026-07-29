import { isIP } from 'node:net';
import { Resolver } from 'node:dns/promises';
import { lookup } from 'node:dns/promises';
import { Agent, fetch, type Response as UndiciResponse } from 'undici';
import { RelayHttpError } from './errors.js';

export type ResolvedAddress = { address: string; family: 4 | 6 };
export type DnsResolver = { resolve(hostname: string): Promise<ResolvedAddress[]> };

export class SystemDnsResolver implements DnsResolver {
  private readonly resolver = new Resolver();

  public async resolve(hostname: string): Promise<ResolvedAddress[]> {
    const direct = isIP(hostname);
    if (direct === 4 || direct === 6) return [{ address: hostname, family: direct }];
    const [v4, v6] = await Promise.allSettled([this.resolver.resolve4(hostname), this.resolver.resolve6(hostname)]);
    const records: ResolvedAddress[] = [];
    if (v4.status === 'fulfilled') records.push(...v4.value.map((address) => ({ address, family: 4 as const })));
    if (v6.status === 'fulfilled') records.push(...v6.value.map((address) => ({ address, family: 6 as const })));
    return records;
  }
}

class SystemHostResolver implements DnsResolver {
  public async resolve(hostname: string): Promise<ResolvedAddress[]> {
    return (await lookup(hostname, { all: true, verbatim: true }))
      .flatMap((entry) => entry.family === 4 || entry.family === 6
        ? [{ address: entry.address, family: entry.family }]
        : []);
  }
}

export type VettedOrigin = { baseUrl: string; hostname: string; address: ResolvedAddress };
export type EgressResponse = { response: UndiciResponse; close(): Promise<void> };

export class EgressPolicy {
  public constructor(
    private readonly allowedHosts: ReadonlySet<string>,
    private readonly resolver: DnsResolver = new SystemDnsResolver(),
    private readonly trustedInternalHosts: ReadonlySet<string> = new Set(),
    private readonly hostResolver: DnsResolver = new SystemHostResolver()
  ) {}

  public async vetBaseUrl(value: string): Promise<VettedOrigin> {
    let url: URL;
    try {
      url = new URL(value);
    } catch {
      throw new RelayHttpError(400, 'profile_invalid');
    }
    if (url.protocol !== 'https:' || url.username !== '' || url.password !== '' || url.hash !== '' || url.search !== '' || (url.port !== '' && url.port !== '443') || value.includes('%') || !hasNoControlCharacters(value)) {
      throw new RelayHttpError(400, 'profile_invalid');
    }
    const hostname = url.hostname.toLowerCase();
    if (!this.allowedHosts.has(hostname)) throw new RelayHttpError(400, 'profile_invalid');
    const internalAddress = await this.resolveTrustedInternalAddress(hostname);
    if (internalAddress !== undefined) {
      url.pathname = url.pathname.replace(/\/+$/, '') || '/';
      return { baseUrl: url.toString().replace(/\/$/, ''), hostname, address: internalAddress };
    }
    const addresses = await this.resolver.resolve(hostname).catch(() => []);
    const publicAddress = addresses.find((entry) => isPublicAddress(entry.address));
    if (publicAddress === undefined || addresses.some((entry) => !isPublicAddress(entry.address))) {
      throw new RelayHttpError(400, 'profile_invalid');
    }
    url.pathname = url.pathname.replace(/\/+$/, '') || '/';
    return { baseUrl: url.toString().replace(/\/$/, ''), hostname, address: publicAddress };
  }

  private async resolveTrustedInternalAddress(hostname: string): Promise<ResolvedAddress | undefined> {
    if (!this.trustedInternalHosts.has(hostname)) return undefined;
    const addresses = await this.hostResolver.resolve(hostname).catch(() => []);
    if (addresses.length !== 1) return undefined;
    const address = addresses[0];
    return address !== undefined && isTrustedInternalAddress(address.address) ? address : undefined;
  }
}

export class UpstreamEgress {
  public constructor(private readonly policy: EgressPolicy) {}

  public async validateProfile(baseUrl: string, apiKey: string): Promise<string> {
    const target = await this.policy.vetBaseUrl(baseUrl);
    const upstream = await this.request(target, new URL('models', `${target.baseUrl}/`), apiKey, undefined);
    try {
      const { response } = upstream;
      if (response.status >= 300 && response.status < 400) throw new RelayHttpError(400, 'profile_invalid');
      if (response.status === 401 || response.status === 403) throw new RelayHttpError(400, 'profile_invalid');
      if (response.status < 200 || response.status >= 300) throw new RelayHttpError(400, 'profile_invalid');
      return target.baseUrl;
    } finally {
      await upstream.response.body?.cancel().catch(() => undefined);
      await upstream.close();
    }
  }

  public async openResponses(baseUrl: string, apiKey: string, payload: unknown, idempotencyKey: string, signal: AbortSignal): Promise<EgressResponse> {
    const target = await this.policy.vetBaseUrl(baseUrl);
    const upstream = await this.request(target, new URL('responses', `${target.baseUrl}/`), apiKey, JSON.stringify(payload), signal, idempotencyKey);
    const { response } = upstream;
    if (response.status >= 300 && response.status < 400) {
      await response.body?.cancel().catch(() => undefined);
      await upstream.close();
      throw new RelayHttpError(400, 'profile_invalid');
    }
    return upstream;
  }

  protected async request(target: VettedOrigin, url: URL, apiKey: string, body?: string, signal?: AbortSignal, idempotencyKey?: string): Promise<EgressResponse> {
    const dispatcher = new Agent({
      connect: {
        // Undici asks Node's connector for every address (`all: true`). In that
        // mode dns.lookup expects an address record array, not the normal
        // address/family callback pair. Preserve the vetted-address pin in
        // both lookup forms so a profile test cannot silently fall back to a
        // fresh DNS resolution.
        lookup: (_hostname, options, callback) => {
          if (options.all === true) {
            callback(null, [target.address]);
            return;
          }
          callback(null, target.address.address, target.address.family);
        }
      },
      headersTimeout: 60_000,
      bodyTimeout: 35 * 60_000,
      connectTimeout: 15_000
    });
    try {
      const response = await fetch(url, {
        method: body === undefined ? 'GET' : 'POST',
        headers: {
          authorization: `Bearer ${apiKey}`,
          accept: body === undefined ? 'application/json' : 'text/event-stream',
          ...(body === undefined ? {} : { 'content-type': 'application/json', 'idempotency-key': idempotencyKey ?? '' })
        },
        ...(body === undefined ? {} : { body }),
        redirect: 'manual',
        ...(signal === undefined ? {} : { signal }),
        dispatcher
      });
      return { response, close: () => dispatcher.close().catch(() => undefined) };
    } catch {
      await dispatcher.close().catch(() => undefined);
      throw new RelayHttpError(502, 'profile_invalid');
    }
  }
}

export function isPublicAddress(address: string): boolean {
  const family = isIP(address);
  if (family === 4) {
    const values = address.split('.').map(Number);
    const [a, b] = values;
    if (values.length !== 4 || a === undefined || b === undefined) return false;
    if (a === 0 || a === 10 || a === 127 || a >= 224) return false;
    if (a === 100 && b >= 64 && b <= 127) return false;
    if (a === 169 && b === 254) return false;
    if (a === 172 && b >= 16 && b <= 31) return false;
    if (a === 192 && (b === 0 || b === 168)) return false;
    if (a === 198 && (b === 18 || b === 19 || b === 51)) return false;
    if (a === 203 && b === 0) return false;
    return true;
  }
  if (family === 6) {
    const bytes = ipv6Bytes(address);
    if (bytes === undefined) return false;
    const embeddedIpv4 = embeddedIpv4Address(bytes);
    if (embeddedIpv4 !== undefined) return isPublicAddress(embeddedIpv4);
    if (bytes.every((value) => value === 0) || (bytes.slice(0, 15).every((value) => value === 0) && bytes[15] === 1)) return false;
    if ((bytes[0]! & 0xfe) === 0xfc || (bytes[0] === 0xfe && (bytes[1]! & 0xc0) === 0x80) || bytes[0] === 0xff) return false;
    if (bytes[0] === 0x20 && bytes[1] === 0x01 && bytes[2] === 0x0d && bytes[3] === 0xb8) return false;
    return true;
  }
  return false;
}

function isTrustedInternalAddress(address: string): boolean {
  if (isIP(address) !== 4) return false;
  const values = address.split('.').map(Number);
  const [first, second] = values;
  const fourth = values[3];
  // Docker's Linux host-gateway mapping is a bridge gateway, normally
  // 172.16.0.1 through 172.31.255.1. Keep this exception narrower than the
  // general private-address space so a trusted hostname cannot become a
  // generic loopback, metadata, or LAN egress route.
  return values.length === 4 && first === 172 && second !== undefined && second >= 16 && second <= 31 && fourth === 1;
}

function ipv6Bytes(address: string): Uint8Array | undefined {
  const normalized = address.toLowerCase();
  const separator = normalized.indexOf('::');
  if (separator !== normalized.lastIndexOf('::')) return undefined;
  const head = separator < 0 ? normalized : normalized.slice(0, separator);
  const tail = separator < 0 ? '' : normalized.slice(separator + 2);
  const headParts = head.length === 0 ? [] : head.split(':');
  const tailParts = tail.length === 0 ? [] : tail.split(':');
  const parts = [...headParts, ...tailParts];
  const dottedIndex = parts.findIndex((part) => part.includes('.'));
  if (dottedIndex >= 0) {
    if (dottedIndex !== parts.length - 1) return undefined;
    const dotted = parts[dottedIndex]?.split('.').map(Number);
    if (dotted === undefined || dotted.length !== 4 || dotted.some((value) => !Number.isInteger(value) || value < 0 || value > 255)) return undefined;
    parts.splice(dottedIndex, 1, ((dotted[0]! << 8) | dotted[1]!).toString(16), ((dotted[2]! << 8) | dotted[3]!).toString(16));
  }
  const missing = 8 - parts.length;
  if ((separator < 0 && missing !== 0) || missing < 0) return undefined;
  const expanded: string[] = separator < 0 ? parts : [...headParts, ...Array<string>(missing).fill('0'), ...tailParts];
  // Rebuild after dotted conversion, because the original head/tail split may
  // still carry the dotted final component.
  const compact: string[] = separator < 0 ? expanded : [...parts.slice(0, headParts.length), ...Array<string>(missing).fill('0'), ...parts.slice(headParts.length)];
  if (compact.length !== 8 || compact.some((part) => !/^[0-9a-f]{1,4}$/.test(part))) return undefined;
  const bytes = new Uint8Array(16);
  compact.forEach((part, index) => {
    const value = Number.parseInt(part, 16);
    bytes[index * 2] = value >>> 8;
    bytes[index * 2 + 1] = value & 0xff;
  });
  return bytes;
}

function embeddedIpv4Address(bytes: Uint8Array): string | undefined {
  const compatible = bytes.slice(0, 12).every((value) => value === 0);
  const mapped = bytes.slice(0, 10).every((value) => value === 0) && bytes[10] === 0xff && bytes[11] === 0xff;
  if (!compatible && !mapped) return undefined;
  return `${bytes[12]}.${bytes[13]}.${bytes[14]}.${bytes[15]}`;
}

function hasNoControlCharacters(value: string): boolean {
  return [...value].every((character) => {
    const code = character.charCodeAt(0);
    return code > 31 && code !== 127;
  });
}
