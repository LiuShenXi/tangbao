import { http } from '@kit.NetworkKit';
import { ApiKeyVaultPort } from '../../domain/ports/ChatPorts';
import { normalizeBaseUrl } from '../../domain/url/UrlPolicy';
import {
  ConnectionFailureCategory,
  ConnectionProbePort,
  ConnectionTestInput,
  ConnectionTestResult,
  safeProbeMessage
} from '../../application/configuration/ConfigurationContracts';

const PROBE_TIMEOUT_MS = 10_000;

export interface HttpProbeResponse {
  statusCode: number;
}

interface CodedNetworkFailure extends Error {
  code?: number;
}

/** A tiny injectable NetworkKit boundary; it does not expose response text. */
export interface HttpProbeGateway {
  post(url: string, authorization: string, body: string): Promise<HttpProbeResponse>;
}

/**
 * Uses NetworkKit's non-streaming request API for the onboarding test. The
 * response body, headers and request data are never logged, returned, or
 * persisted. Each native request is destroyed regardless of outcome.
 */
export class NetworkKitHttpProbeGateway implements HttpProbeGateway {
  async post(url: string, authorization: string, body: string): Promise<HttpProbeResponse> {
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        extraData: body,
        usingCache: false,
        connectTimeout: PROBE_TIMEOUT_MS,
        readTimeout: PROBE_TIMEOUT_MS,
        header: {
          'Content-Type': 'application/json',
          'Authorization': authorization
        }
      });
      return { statusCode: response.responseCode };
    } finally {
      request.destroy();
    }
  }
}

/**
 * Minimal Responses API probe. The selected saved credential is read exactly
 * at the request boundary; a visible replacement field may supply a temporary
 * override and is never copied into any object retained by this class.
 */
export class ConnectionProbe implements ConnectionProbePort {
  private readonly vault: ApiKeyVaultPort;
  private readonly gateway: HttpProbeGateway;

  constructor(vault: ApiKeyVaultPort, gateway: HttpProbeGateway = new NetworkKitHttpProbeGateway()) {
    this.vault = vault;
    this.gateway = gateway;
  }

  async probe(input: ConnectionTestInput): Promise<ConnectionTestResult> {
    const normalized = normalizeBaseUrl(input.baseUrl);
    if (!normalized.valid || !isSafeModelId(input.modelId)) {
      return failed('invalid');
    }
    const credential = input.credentialOverride === undefined
      ? await this.vault.getForRequest(input.modelKind)
      : input.credentialOverride;
    if (credential === undefined || credential.trim().length === 0) {
      return failed('auth');
    }

    try {
      const response = await this.gateway.post(
        normalized.value + '/responses',
        'Bearer ' + credential,
        minimalResponseBody(input.modelId)
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return { status: 'connected', message: '连接成功。' };
      }
      return failed(categoryForStatus(response.statusCode));
    } catch (error) {
      return failed(categoryForError(error));
    }
  }
}

function minimalResponseBody(modelId: string): string {
  // No stream, history, images, tools, rendered text, or provider-specific
  // fields are included in a configuration probe.
  return JSON.stringify({ model: modelId.trim(), input: 'ping', store: false });
}

function failed(category: ConnectionFailureCategory): ConnectionTestResult {
  return { status: 'failed', category: category, message: safeProbeMessage(category) };
}

function categoryForStatus(statusCode: number): ConnectionFailureCategory {
  if (statusCode === 401 || statusCode === 403) {
    return 'auth';
  }
  if (statusCode === 408 || statusCode === 504) {
    return 'timeout';
  }
  if (statusCode === 400 || statusCode === 404 || statusCode === 405 || statusCode === 422) {
    return 'invalid';
  }
  if (statusCode === 429 || statusCode >= 500) {
    return 'unavailable';
  }
  return 'network';
}

function categoryForError(error: Object): ConnectionFailureCategory {
  if (hasNumericCode(error, 2300028)) {
    return 'timeout';
  }
  if (hasNumericCode(error, 2300094) || hasNumericCode(error, 201)) {
    return 'auth';
  }
  if (hasNumericCode(error, 401) || hasNumericCode(error, 2300003)) {
    return 'invalid';
  }
  if (hasNumericCode(error, 2300999)) {
    return 'unavailable';
  }
  return 'network';
}

function hasNumericCode(error: Object, expected: number): boolean {
  if (!(error instanceof Error)) {
    return false;
  }
  const candidate = error as CodedNetworkFailure;
  return candidate.code === expected;
}

function isSafeModelId(modelId: string): boolean {
  const value = modelId.trim();
  return value.length > 0 && value.length <= 128 && !/[\s\u0000-\u001f\u007f]/.test(value);
}
