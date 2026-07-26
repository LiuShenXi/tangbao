/**
 * Deployment wiring belongs outside user-editable provider profiles. A local
 * build is intentionally unusable until its deployment injects a relay URL.
 */
export interface RelayClientConfigurationPort {
  /** Undefined means deployment did not inject a relay ingress. */
  relayBaseUrl(): string | undefined;
  /** Debug-only deployment CA for the injected relay ingress. */
  relayCaPem(): string | undefined;
  isConfigured(): boolean;
}

const RELAY_INGRESS_PATTERN: RegExp = /^https:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?(?:\/(?:[A-Za-z0-9/\-._~!$&()*+,;=:@]|%[0-9A-Fa-f]{2})*)?$/;

export class RelayClientConfiguration implements RelayClientConfigurationPort {
  private readonly value: string | undefined;
  private readonly caPem: string | undefined;

  constructor(value?: string, caPem?: string) {
    this.value = normalizeRelayBaseUrl(value);
    // A CA is meaningful only for an injected HTTPS ingress. Production and
    // normal debug builds therefore continue to use the system trust store.
    this.caPem = this.value === undefined ? undefined : caPem;
  }

  relayBaseUrl(): string | undefined {
    return this.value;
  }

  relayCaPem(): string | undefined { return this.caPem; }

  isConfigured(): boolean { return this.value !== undefined; }
}

export function normalizeRelayBaseUrl(value: string | undefined): string | undefined {
  if (value === undefined) {
    return undefined;
  }
  const trimmed = value.trim();
  if (!RELAY_INGRESS_PATTERN.test(trimmed)) {
    return undefined;
  }
  const port = /^https:\/\/[A-Za-z0-9.-]+:([0-9]{1,5})(?:\/|$)/.exec(trimmed);
  if (port !== null && (Number(port[1]) < 1 || Number(port[1]) > 65535)) {
    return undefined;
  }
  return trimmed.endsWith('/') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
}
