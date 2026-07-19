export type UrlValidationReason = 'empty' | 'invalid' | 'unsupportedScheme' | 'insecureScheme';

export interface UrlValidationResult {
  valid: boolean;
  /** Empty only when validation fails. */
  value: string;
  reason?: UrlValidationReason;
}

/** Accepts only URLs that the future UrlLauncher is allowed to open. */
export function normalizeOpenableUrl(value: string): UrlValidationResult {
  return normalizeUrl(value, true);
}

/**
 * Normalises a configured service base URL. HTTPS is required by default;
 * explicit local-development HTTP support can be enabled by a future setting.
 */
export function normalizeBaseUrl(value: string, allowHttp: boolean = false): UrlValidationResult {
  const result = normalizeUrl(value, allowHttp);
  if (!result.valid) {
    return result;
  }
  // A request builder appends `/responses` to this value. Query strings and
  // fragments would turn that append into a different request, so they are
  // never meaningful or safe in a configured service root.
  if (result.value.indexOf('?') >= 0 || result.value.indexOf('#') >= 0) {
    return { valid: false, value: '', reason: 'invalid' };
  }
  if (!allowHttp && result.value.substring(0, 8) !== 'https://') {
    return { valid: false, value: '', reason: 'insecureScheme' };
  }
  return result;
}

export function isOpenableUrl(value: string): boolean {
  return normalizeOpenableUrl(value).valid;
}

function normalizeUrl(value: string, allowHttp: boolean): UrlValidationResult {
  const trimmed = value.trim();
  if (trimmed.length === 0) {
    return { valid: false, value: '', reason: 'empty' };
  }
  if (/\s/.test(trimmed)) {
    return { valid: false, value: '', reason: 'invalid' };
  }
  if (hasControlCharacter(trimmed) || trimmed.indexOf('\\') >= 0) {
    return { valid: false, value: '', reason: 'invalid' };
  }

  const matched = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/([^\/?#]+)([^\s]*)$/.exec(trimmed);
  if (matched === null) {
    return { valid: false, value: '', reason: 'invalid' };
  }

  const scheme = matched[1].toLowerCase();
  if (scheme !== 'https' && scheme !== 'http') {
    return { valid: false, value: '', reason: 'unsupportedScheme' };
  }
  if (scheme === 'http' && !allowHttp) {
    return { valid: false, value: '', reason: 'insecureScheme' };
  }

  const authority = normalizeAuthority(matched[2], scheme);
  if (authority === undefined) {
    return { valid: false, value: '', reason: 'invalid' };
  }
  return { valid: true, value: stripTrailingSlashes(scheme + '://' + authority + matched[3]) };
}

function normalizeAuthority(authority: string, scheme: string): string | undefined {
  if (authority.length === 0 || authority.indexOf('@') >= 0) {
    return undefined;
  }

  let host = '';
  let port: string | undefined = undefined;
  if (authority.charAt(0) === '[') {
    const closingBracket = authority.indexOf(']');
    if (closingBracket <= 1 || closingBracket !== authority.lastIndexOf(']')) {
      return undefined;
    }
    const ipv6Literal = authority.substring(1, closingBracket);
    if (!isValidIpv6Literal(ipv6Literal)) {
      return undefined;
    }
    host = '[' + ipv6Literal.toLowerCase() + ']';
    const afterHost = authority.substring(closingBracket + 1);
    if (afterHost.length > 0) {
      if (afterHost.charAt(0) !== ':') {
        return undefined;
      }
      port = normalizePort(afterHost.substring(1));
      if (port === undefined) {
        return undefined;
      }
    }
  } else {
    const firstColon = authority.indexOf(':');
    const lastColon = authority.lastIndexOf(':');
    if (firstColon !== lastColon) {
      return undefined;
    }
    const rawHost = firstColon >= 0 ? authority.substring(0, firstColon) : authority;
    const normalizedHost = normalizeHost(rawHost);
    if (normalizedHost === undefined) {
      return undefined;
    }
    host = normalizedHost;
    if (firstColon >= 0) {
      port = normalizePort(authority.substring(firstColon + 1));
      if (port === undefined) {
        return undefined;
      }
    }
  }

  let normalized = port === undefined ? host : host + ':' + port;
  if (scheme === 'https' && normalized.endsWith(':443')) {
    normalized = normalized.substring(0, normalized.length - 4);
  }
  if (scheme === 'http' && normalized.endsWith(':80')) {
    normalized = normalized.substring(0, normalized.length - 3);
  }
  if (normalized.length === 0 || normalized === ':' || normalized.indexOf(':') === 0) {
    return undefined;
  }
  return normalized;
}

function stripTrailingSlashes(url: string): string {
  const queryIndex = url.search(/[?#]/);
  const prefix = queryIndex >= 0 ? url.substring(0, queryIndex) : url;
  const suffix = queryIndex >= 0 ? url.substring(queryIndex) : '';
  let normalizedPrefix = prefix;
  while (normalizedPrefix.endsWith('/')) {
    normalizedPrefix = normalizedPrefix.substring(0, normalizedPrefix.length - 1);
  }
  return normalizedPrefix + suffix;
}

function hasControlCharacter(value: string): boolean {
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if (code <= 0x1f || code === 0x7f) {
      return true;
    }
  }
  return false;
}

function normalizePort(value: string): string | undefined {
  if (!/^\d+$/.test(value)) {
    return undefined;
  }
  const numericPort = Number(value);
  if (numericPort < 1 || numericPort > 65535) {
    return undefined;
  }
  return numericPort.toString();
}

function normalizeHost(value: string): string | undefined {
  if (value.length === 0 || value.length > 253) {
    return undefined;
  }
  const labels = value.split('.');
  let allNumeric = true;
  for (let index = 0; index < labels.length; index += 1) {
    if (!/^\d+$/.test(labels[index])) {
      allNumeric = false;
      break;
    }
  }
  if (allNumeric) {
    return normalizeIpv4(labels);
  }

  for (let index = 0; index < labels.length; index += 1) {
    const label = labels[index];
    if (label.length === 0 || label.length > 63 || !/^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$/.test(label)) {
      return undefined;
    }
    // Reject alternate numeric spellings that URL implementations can treat
    // as an IPv4 address, rather than as the hostname displayed to the user.
    if (/^0[xX][0-9A-Fa-f]+$/.test(label) || /^0[0-7]+$/.test(label)) {
      return undefined;
    }
  }
  return value.toLowerCase();
}

function normalizeIpv4(labels: Array<string>): string | undefined {
  if (labels.length !== 4) {
    return undefined;
  }
  let normalized = '';
  for (let index = 0; index < labels.length; index += 1) {
    const label = labels[index];
    if (label.length > 1 && label.charAt(0) === '0') {
      return undefined;
    }
    const octet = Number(label);
    if (octet < 0 || octet > 255) {
      return undefined;
    }
    normalized += index === 0 ? octet.toString() : '.' + octet.toString();
  }
  return normalized;
}

function isValidIpv6Literal(value: string): boolean {
  if (!/^[0-9A-Fa-f:]+$/.test(value) || value.indexOf(':') < 0 || value.indexOf(':::') >= 0) {
    return false;
  }
  const compressionIndex = value.indexOf('::');
  if (compressionIndex !== value.lastIndexOf('::')) {
    return false;
  }
  const parts = value.split(':');
  let componentCount = 0;
  for (let index = 0; index < parts.length; index += 1) {
    if (parts[index].length > 0) {
      if (parts[index].length > 4) {
        return false;
      }
      componentCount += 1;
    }
  }
  return compressionIndex >= 0 ? componentCount <= 7 : componentCount === 8;
}
