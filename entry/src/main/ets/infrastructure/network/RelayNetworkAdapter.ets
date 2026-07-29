import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { appError, AppError } from '../../domain/common/AppError';
import {
  RefreshCredentialVaultPort,
  RelayAuthenticationPort,
  RelayChatPort,
  RelayProfilePort,
  RequestImageData
} from '../../domain/ports/ChatPorts';
import {
  RelayAuthenticationState,
  RelayEvent,
  RelayEventObserver,
  RelayJobCreateInput,
  RelayJobDescriptor,
  RelayOperationFailure,
  RelayProfile,
  RelayProfileValidationResult,
  RelayProfileUpsert,
  RelaySession,
  RelaySubscription,
  RelayUpload
} from '../../domain/relay/RelayContracts';
import { ModelKind } from '../../domain/model/ModelProfile';
import { Utf8SseDecoder } from './Utf8SseDecoder';
import { RelayClientConfigurationPort } from './RelayClientConfiguration';
import { RelayEventDecoder } from './RelayEventDecoder';

const RELAY_TIMEOUT_MS = 30_000;
const RELAY_POLL_INTERVAL_MS = 750;
const RELAY_ACCESS_REFRESH_MARGIN_MS = 30_000;

export interface RelayHttpResponse {
  statusCode: number;
  body: string;
}

export interface RelayHttpGateway {
  request(method: 'GET' | 'POST' | 'PUT' | 'DELETE', url: string, authorization: string | undefined, body?: string | ArrayBuffer, contentType?: string, caPem?: string): Promise<RelayHttpResponse>;
}

interface RelayProfileUpdateBody {
  baseUrl: string;
  modelId: string;
  displayName: string;
  effort: string;
  apiKey?: string;
}

interface RelaySseFrame {
  data: string;
  done: boolean;
}

/** Native adapter; response text remains inside the normalizing decoder boundary. */
export class NetworkKitRelayGateway implements RelayHttpGateway {
  async request(method: 'GET' | 'POST' | 'PUT' | 'DELETE', url: string, authorization: string | undefined, body?: string | ArrayBuffer, contentType?: string, caPem?: string): Promise<RelayHttpResponse> {
    const request = http.createHttp();
    try {
      const headers: Record<string, string> = { 'Accept': 'application/json' };
      if (authorization !== undefined) {
        headers['Authorization'] = authorization;
      }
      if (contentType !== undefined) {
        headers['Content-Type'] = contentType;
      }
      const options: http.HttpRequestOptions = {
        method: methodFor(method),
        extraData: body,
        usingCache: false,
        connectTimeout: RELAY_TIMEOUT_MS,
        readTimeout: RELAY_TIMEOUT_MS,
        header: headers
      };
      if (caPem !== undefined) {
        options.caData = caPem;
      }
      const response = await request.request(url, options);
      return { statusCode: response.responseCode, body: responseText(response.result) };
    } finally {
      request.destroy();
    }
  }

}

/** NetworkKit returns an ArrayBuffer for some SSE media types even on request(). */
function responseText(result: string | Object): string {
  if (typeof result === 'string') {
    return result;
  }
  if (result instanceof ArrayBuffer) {
    return util.TextDecoder.create('utf-8', { fatal: false, ignoreBOM: true }).decodeToString(new Uint8Array(result), { stream: false });
  }
  return '';
}

/** Stable safe failure used when a relay transport cannot return an accepted contract. */
export class RelayClientFailure extends RelayOperationFailure {
  constructor(error: AppError) {
    super(error);
  }
}

interface RelayReplayProgress {
  lastSequence: number;
  terminal: boolean;
}

interface RelaySubscriptionAuthorization {
  value: string;
  expiresAt: number;
}

/** A closeable, serialized finite replay loop for API-24 GET delivery. */
class RelayPollingSubscription implements RelaySubscription {
  private readonly adapter: RelayNetworkAdapter;
  private readonly jobId: string;
  private authorization: RelaySubscriptionAuthorization | undefined;
  private readonly observer: RelayEventObserver;
  private cursor: number;
  private closed: boolean = false;
  private timerId: number | undefined = undefined;

  constructor(adapter: RelayNetworkAdapter, jobId: string, authorization: RelaySubscriptionAuthorization, afterSequence: number, observer: RelayEventObserver) {
    this.adapter = adapter;
    this.jobId = jobId;
    this.authorization = authorization;
    this.cursor = afterSequence;
    this.observer = observer;
    this.observer.onConnectionState('recovering');
    void this.poll();
  }

  close(): void {
    this.closed = true;
    // An access token is held only for this in-flight replay subscription.
    this.authorization = undefined;
    if (this.timerId !== undefined) {
      clearTimeout(this.timerId);
      this.timerId = undefined;
    }
  }

  private async poll(): Promise<void> {
    if (this.closed) {
      return;
    }
    try {
      if (this.authorization === undefined || this.authorization.expiresAt <= Date.now() + RELAY_ACCESS_REFRESH_MARGIN_MS) {
        this.authorization = await this.adapter.replayAuthorization();
      }
      const progress = await this.adapter.replayOnce(this.jobId, this.authorization.value, this.cursor, this.observer);
      if (this.closed) {
        return;
      }
      this.cursor = progress.lastSequence;
      if (progress.terminal) {
        this.closed = true;
        return;
      }
      this.observer.onConnectionState('connected');
    } catch (_) {
      if (!this.closed) {
        this.observer.onConnectionState('offline');
      }
    }
    if (!this.closed) {
      this.timerId = setTimeout((): void => {
        this.timerId = undefined;
        void this.poll();
      }, RELAY_POLL_INTERVAL_MS);
    }
  }
}

/**
 * The access token never crosses this class. It is process-local here; its
 * opaque refresh counterpart is immediately delegated to secure storage.
 */
export class RelayNetworkAdapter implements RelayChatPort, RelayAuthenticationPort, RelayProfilePort {
  private readonly configuration: RelayClientConfigurationPort;
  private readonly vault: RefreshCredentialVaultPort;
  private readonly gateway: RelayHttpGateway;
  private readonly decoder: RelayEventDecoder;
  /** Serializes single-use refresh-token rotation without caching access tokens. */
  private authorizationTail: Promise<void> = Promise.resolve();

  constructor(
    configuration: RelayClientConfigurationPort,
    vault: RefreshCredentialVaultPort,
    gateway: RelayHttpGateway = new NetworkKitRelayGateway(),
    decoder: RelayEventDecoder = new RelayEventDecoder()
  ) {
    this.configuration = configuration;
    this.vault = vault;
    this.gateway = gateway;
    this.decoder = decoder;
  }

  isConfigured(): boolean {
    return this.configuration.isConfigured();
  }

  async restore(): Promise<RelayAuthenticationState> {
    const refreshToken = await this.vault.load();
    if (refreshToken === undefined) {
      return { signedIn: false };
    }
    if (!this.configuration.isConfigured()) {
      return { signedIn: true, offline: true };
    }
    try {
      const session = await this.serializedRefreshSession();
      return { signedIn: true, sessionId: session.sessionId };
    } catch (error) {
      if (isAuthenticationFailure(error)) {
        await this.clearSession();
        return { signedIn: false };
      }
      // A saved refresh credential remains locally valid through a temporary
      // relay outage or retryable contract/network failure. Only an explicit
      // authentication rejection returns the app to onboarding.
      return { signedIn: true, offline: true };
    }
  }

  async register(email: string, password: string): Promise<RelayAuthenticationState> {
    return await this.authenticate('/v1/auth/register', email, password);
  }

  async login(email: string, password: string): Promise<RelayAuthenticationState> {
    return await this.authenticate('/v1/auth/login', email, password);
  }

  async signOut(): Promise<void> {
    try {
      const token = await this.authorization();
      await this.requestJson('DELETE', '/v1/auth/session', token);
    } catch (_) {
      // Explicit local sign-out must always make the saved session unusable.
    } finally {
      await this.clearSession();
    }
  }

  async listProfiles(): Promise<Array<RelayProfile>> {
    const response = await this.authorizedJson('GET', '/v1/model-profiles');
    const profiles = this.decoder.decodeProfiles(response.body);
    if (profiles === undefined) {
      throw invalidRelayContract();
    }
    return profiles;
  }

  async saveProfile(profile: RelayProfileUpsert): Promise<RelayProfile> {
    const body = profileUpdateBody(profile);
    const response = await this.authorizedJson('PUT', '/v1/model-profiles/' + profile.kind, JSON.stringify(body));
    const decoded = this.decoder.decodeProfile(response.body);
    if (decoded === undefined) {
      throw invalidRelayContract();
    }
    return decoded;
  }

  async testProfile(profile: RelayProfileUpsert): Promise<RelayProfileValidationResult> {
    try {
      await this.authorizedJson('POST', '/v1/model-profiles/' + profile.kind + '/test', JSON.stringify(profileUpdateBody(profile)));
      return { status: 'connected' };
    } catch (error) {
      return { status: 'failed', category: validationFailureCategory(error) };
    }
  }

  async removeProfile(kind: ModelKind): Promise<void> {
    await this.authorizedJson('DELETE', '/v1/model-profiles/' + kind);
  }

  async uploadImage(image: RequestImageData): Promise<RelayUpload> {
    const imageData = decodeImageDataUrl(image.dataUrl);
    if (imageData === undefined) {
      throw new RelayClientFailure(appError('invalidRequest', 'The selected image is unavailable.', false, 'invalid_upload'));
    }
    const response = await this.authorizedJson('POST', '/v1/uploads', imageData.bytes.buffer, imageData.mimeType);
    const record = parseUpload(response.body);
    if (record === undefined) {
      throw invalidRelayContract();
    }
    return record;
  }

  async createJob(input: RelayJobCreateInput): Promise<RelayJobDescriptor> {
    const response = await this.authorizedJson('POST', '/v1/jobs', JSON.stringify(input));
    const job = this.decoder.decodeJob(response.body);
    if (job === undefined) {
      throw invalidRelayContract();
    }
    return job;
  }

  async getJob(jobId: string): Promise<RelayJobDescriptor> {
    const response = await this.authorizedJson('GET', '/v1/jobs/' + encodeURIComponent(jobId));
    const job = this.decoder.decodeJob(response.body);
    if (job === undefined) {
      throw invalidRelayContract();
    }
    return job;
  }

  async replay(jobId: string, afterSequence: number, observer: RelayEventObserver): Promise<RelaySubscription> {
    const authorization = await this.replayAuthorization();
    return new RelayPollingSubscription(this, jobId, authorization, afterSequence, observer);
  }

  async acknowledge(jobId: string, lastSequence: number): Promise<void> {
    await this.authorizedJson('POST', '/v1/jobs/' + encodeURIComponent(jobId) + '/ack', JSON.stringify({ lastSequence: lastSequence }));
  }

  async cancel(jobId: string): Promise<RelayJobDescriptor> {
    const response = await this.authorizedJson('POST', '/v1/jobs/' + encodeURIComponent(jobId) + '/cancel', '{}');
    const job = this.decoder.decodeJob(response.body);
    if (job === undefined) {
      throw invalidRelayContract();
    }
    return job;
  }

  private async authenticate(path: string, email: string, password: string): Promise<RelayAuthenticationState> {
    const response = await this.requestJson('POST', path, undefined, JSON.stringify({ email: email, password: password }));
    const session = this.decoder.decodeSession(response.body);
    const refresh = this.decoder.decodeRefreshToken(response.body);
    if (session === undefined || refresh === undefined) {
      throw invalidRelayContract();
    }
    await this.setSession(session, refresh);
    return { signedIn: true, sessionId: session.sessionId };
  }

  private async authorizedJson(method: 'GET' | 'POST' | 'PUT' | 'DELETE', path: string, body?: string | ArrayBuffer, contentType: string = 'application/json'): Promise<RelayHttpResponse> {
    const authorization = await this.authorization();
    return await this.requestJson(method, path, authorization, body, contentType);
  }

  private async requestJson(method: 'GET' | 'POST' | 'PUT' | 'DELETE', path: string, authorization: string | undefined, body?: string | ArrayBuffer, contentType: string = 'application/json'): Promise<RelayHttpResponse> {
    const response = await this.gateway.request(method, this.url(path), authorization, body, contentType, this.configuration.relayCaPem());
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response;
    }
    throw new RelayClientFailure(errorForStatus(response.statusCode));
  }

  private async authorization(): Promise<string> {
    const authorization = await this.replayAuthorization();
    return authorization.value;
  }

  /** A polling subscription refreshes only near expiry, never once per batch. */
  async replayAuthorization(): Promise<RelaySubscriptionAuthorization> {
    if (!this.configuration.isConfigured()) {
      throw new RelayClientFailure(appError('networkUnavailable', 'The relay service is not configured.', true, 'relay_unconfigured'));
    }
    try {
      const session = await this.serializedRefreshSession();
      return { value: 'Bearer ' + session.accessToken, expiresAt: session.accessTokenExpiresAt };
    } catch (error) {
      if (isAuthenticationFailure(error)) {
        await this.clearSession();
      }
      if (error instanceof RelayClientFailure) {
        throw error;
      }
      throw new RelayClientFailure(appError('networkUnavailable', 'The relay is temporarily unavailable.', true, 'relay_offline'));
    }
  }

  private async setSession(_session: RelaySession, refreshToken: string): Promise<void> {
    await this.vault.save(refreshToken);
  }

  private async clearSession(): Promise<void> {
    await this.vault.clear();
  }

  /**
   * Refresh tokens rotate on every exchange. Load the token only after the
   * prior exchange has saved its replacement, otherwise foreground/network
   * recovery can race itself and invalidate a healthy session with a 401.
   */
  private async serializedRefreshSession(): Promise<RelaySession> {
    const next = this.authorizationTail.then(
      async (): Promise<RelaySession> => await this.refreshStoredSession(),
      async (): Promise<RelaySession> => await this.refreshStoredSession()
    );
    this.authorizationTail = next.then(
      (): void => {},
      (): void => {}
    );
    return await next;
  }

  private async refreshStoredSession(): Promise<RelaySession> {
    const refreshToken = await this.vault.load();
    if (refreshToken === undefined) {
      throw new RelayClientFailure(appError('authentication', 'Please sign in to continue.', false, 'session_missing'));
    }
    return await this.refreshSession(refreshToken);
  }

  /** Refreshes one request/subscription access token and immediately leaves it local to this call. */
  private async refreshSession(refreshToken: string): Promise<RelaySession> {
    const response = await this.requestJson('POST', '/v1/auth/refresh', undefined, JSON.stringify({ refreshToken: refreshToken }));
    const session = this.decoder.decodeSession(response.body);
    const replacement = this.decoder.decodeRefreshToken(response.body);
    if (session === undefined || replacement === undefined) {
      throw invalidRelayContract();
    }
    await this.setSession(session, replacement);
    return session;
  }

  async replayOnce(jobId: string, authorization: string, afterSequence: number, observer: RelayEventObserver): Promise<RelayReplayProgress> {
    const url = this.url('/v1/jobs/' + encodeURIComponent(jobId) + '/events?afterSequence=' + afterSequence.toString() + '&once=1');
    const response = await this.gateway.request('GET', url, authorization, undefined, undefined, this.configuration.relayCaPem());
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw new RelayClientFailure(errorForStatus(response.statusCode));
    }
    const decoder = new Utf8SseDecoder();
    const first = await this.publishFrames(decoder.pushText(response.body), observer, afterSequence);
    const final = await this.publishFrames(decoder.finish(), observer, first.lastSequence);
    // A complete SSE record normally arrives from `pushText()`, while
    // `finish()` only flushes an incomplete tail. Keep a terminal recognized
    // in either path; returning only `final` would erase an already-observed
    // terminal whenever the flush has no additional frames.
    return { lastSequence: final.lastSequence, terminal: first.terminal || final.terminal };
  }

  /** Keep replay cursor advancement behind the durable local event cursor. */
  private async publishFrames(frames: Array<RelaySseFrame>, observer: RelayEventObserver, cursor: number): Promise<RelayReplayProgress> {
    let lastSequence = cursor;
    let terminal = false;
    for (let index = 0; index < frames.length; index += 1) {
      if (frames[index].done) {
        continue;
      }
      // The assistant identity is rebound by the repository; the decoder's
      // temporary id exists only to make source/activity records well-formed.
      const event = this.decoder.decodeEvent(frames[index].data, 'relay-message');
      if (event !== undefined) {
        await observer.onEvent(event);
        if (event.seq > lastSequence) {
          lastSequence = event.seq;
        }
        terminal = terminal || event.type === 'terminal';
      }
    }
    return { lastSequence: lastSequence, terminal: terminal };
  }

  private url(path: string): string {
    const baseUrl = this.configuration.relayBaseUrl();
    if (baseUrl === undefined) {
      throw new RelayClientFailure(appError('networkUnavailable', 'The relay service is not configured.', true, 'relay_unconfigured'));
    }
    return baseUrl + path;
  }
}

function methodFor(method: 'GET' | 'POST' | 'PUT' | 'DELETE'): http.RequestMethod {
  if (method === 'GET') {
    return http.RequestMethod.GET;
  }
  if (method === 'PUT') {
    return http.RequestMethod.PUT;
  }
  if (method === 'DELETE') {
    return http.RequestMethod.DELETE;
  }
  return http.RequestMethod.POST;
}

function errorForStatus(status: number): AppError {
  if (status === 401 || status === 403) {
    return appError('authentication', 'Your login session is no longer valid.', false, 'relay_auth');
  }
  if (status === 408 || status === 504) {
    return appError('timeout', 'The relay request timed out.', true, 'relay_timeout');
  }
  if (status === 409 || status === 400 || status === 413 || status === 422) {
    return appError('invalidRequest', 'The relay rejected this request.', false, 'relay_request');
  }
  if (status === 429) {
    return appError('rateLimited', 'The relay is busy. Please retry later.', true, 'relay_rate_limited');
  }
  return appError('networkUnavailable', 'The relay is temporarily unavailable.', true, 'relay_network');
}

function invalidRelayContract(): RelayClientFailure {
  return new RelayClientFailure(appError('unknown', 'The relay returned an invalid response.', true, 'relay_contract'));
}

function profileUpdateBody(profile: RelayProfileUpsert): RelayProfileUpdateBody {
  const body: RelayProfileUpdateBody = {
    baseUrl: profile.baseUrl, modelId: profile.modelId, displayName: profile.displayName, effort: profile.effort
  };
  if (profile.apiKey !== undefined && profile.apiKey.trim().length > 0) {
    body.apiKey = profile.apiKey;
  }
  return body;
}

function validationFailureCategory(error: Object): 'network' | 'auth' | 'timeout' | 'invalid' | 'unavailable' {
  if (!(error instanceof RelayClientFailure)) {
    return 'unavailable';
  }
  if (error.error.kind === 'authentication') {
    return 'auth';
  }
  if (error.error.kind === 'timeout') {
    return 'timeout';
  }
  if (error.error.kind === 'invalidRequest') {
    return 'invalid';
  }
  if (error.error.kind === 'networkUnavailable') {
    return 'network';
  }
  return 'unavailable';
}

function isAuthenticationFailure(error: Object): boolean {
  return error instanceof RelayClientFailure && error.error.kind === 'authentication';
}

interface ImageData {
  mimeType: string;
  bytes: Uint8Array;
}

function decodeImageDataUrl(value: string): ImageData | undefined {
  const matched = /^(data:image\/(png|jpeg|webp);base64,)([A-Za-z0-9+/]+={0,2})$/.exec(value);
  if (matched === null) {
    return undefined;
  }
  const bytes = decodeBase64(matched[3]);
  return bytes === undefined ? undefined : { mimeType: 'image/' + matched[2], bytes: bytes };
}

function decodeBase64(value: string): Uint8Array | undefined {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const padding = value.endsWith('==') ? 2 : (value.endsWith('=') ? 1 : 0);
  const bytes = new Uint8Array((value.length / 4) * 3 - padding);
  let output = 0;
  for (let index = 0; index < value.length; index += 4) {
    const a = alphabet.indexOf(value.charAt(index));
    const b = alphabet.indexOf(value.charAt(index + 1));
    const c = value.charAt(index + 2) === '=' ? 0 : alphabet.indexOf(value.charAt(index + 2));
    const d = value.charAt(index + 3) === '=' ? 0 : alphabet.indexOf(value.charAt(index + 3));
    if (a < 0 || b < 0 || c < 0 || d < 0) {
      return undefined;
    }
    bytes[output++] = (a << 2) | (b >> 4);
    if (output < bytes.length) {
      bytes[output++] = ((b & 15) << 4) | (c >> 2);
    }
    if (output < bytes.length) {
      bytes[output++] = ((c & 3) << 6) | d;
    }
  }
  return bytes;
}

function parseUpload(data: string): RelayUpload | undefined {
  const id = /"uploadId"\s*:\s*"([^"\\]{1,160})"/.exec(data);
  const expiresAt = /"expiresAt"\s*:\s*([0-9]+)/.exec(data);
  if (id === null || expiresAt === null) {
    return undefined;
  }
  const value = Number(expiresAt[1]);
  return Number.isFinite(value) ? { uploadId: id[1], expiresAt: value } : undefined;
}
