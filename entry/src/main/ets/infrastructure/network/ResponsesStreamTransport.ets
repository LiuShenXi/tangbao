import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ChatMessage, ResponseStreamEvent } from '../../domain/chat/ChatEntities';
import { AppError, appError } from '../../domain/common/AppError';
import { ModelSelection } from '../../domain/model/ModelProfile';
import { ApiKeyVaultPort, RequestCancellation, ResponseStreamObserver } from '../../domain/ports/ChatPorts';
import {
  BuiltResponsesRequest,
  ResponsesImageDataUrl,
  ResponsesRequestBuilder,
  ResponsesRequestBuildInput
} from './ResponsesRequestBuilder';
import { ResponsesEventDecoder } from './ResponsesEventDecoder';
import { SseFrame, Utf8SseDecoder } from './Utf8SseDecoder';

/** The compatible provider may not send response headers until model work begins. */
export const STREAM_CONNECT_TIMEOUT_MS: number = 60_000;
export const STREAM_READ_TIMEOUT_MS: number = 300_000;
/**
 * NetworkKit can deliver a substantial part of an SSE response before its
 * requestInStream status promise settles. In particular, some devices do not
 * resolve that promise until dataEnd. Once a Responses lifecycle frame has
 * validated the stream, decode its live events immediately; keep only an
 * unvalidated prefix bounded for HTTP-error classification.
 */
export const MAX_PRE_STATUS_CHUNKS: number = 2_048;
export const MAX_PRE_STATUS_BYTES: number = 8 * 1024 * 1024;
const NETWORK_LOG_DOMAIN: number = 0x5442;
const NETWORK_LOG_TAG: string = 'TangbaoNetwork';

/** Raw request data exists only while this method is executing. */
export interface HttpStreamStart {
  url: string;
  body: string;
  authorization: string;
  connectTimeoutMs: number;
  readTimeoutMs: number;
  usingCache: boolean;
}

export interface HttpStreamingRequest {
  onHeadersReceive(listener: () => void): void;
  onDataReceive(listener: (chunk: ArrayBuffer) => void): void;
  onDataEnd(listener: () => void): void;
  requestInStream(start: HttpStreamStart): Promise<number>;
  destroy(): void;
}

/** Platform boundary used by tests without importing NetworkKit. */
export interface HttpStreamingGateway {
  create(): HttpStreamingRequest;
}

export interface UnknownResponsesEventReporter {
  onUnknownEventType(type: string): void;
}

export interface ResponsesStreamInput {
  baseUrl: string;
  selection: ModelSelection;
  history: Array<ChatMessage>;
  currentMessage: ChatMessage;
  currentImages: Array<ResponsesImageDataUrl>;
  /** The local placeholder that will own normalized sources in Phase F3. */
  assistantMessageId: string;
  webSearchEnabled?: boolean;
}

/**
 * Responses-only streaming lifecycle. It does not persist chat records or
 * retry requests; Phase F3 owns those use-case decisions.
 */
export class ResponsesStreamTransport {
  private readonly vault: ApiKeyVaultPort;
  private readonly gateway: HttpStreamingGateway;
  private readonly requestBuilder: ResponsesRequestBuilder;
  private readonly unknownReporter: UnknownResponsesEventReporter | undefined;

  constructor(
    vault: ApiKeyVaultPort,
    gateway: HttpStreamingGateway,
    requestBuilder: ResponsesRequestBuilder = new ResponsesRequestBuilder(),
    unknownReporter?: UnknownResponsesEventReporter
  ) {
    this.vault = vault;
    this.gateway = gateway;
    this.requestBuilder = requestBuilder;
    this.unknownReporter = unknownReporter;
  }

  async stream(input: ResponsesStreamInput, observer: ResponseStreamObserver): Promise<RequestCancellation> {
    const result = this.requestBuilder.build(toBuildInput(input));
    const run = new StreamingRun(observer, new ResponsesEventDecoder(input.assistantMessageId), this.unknownReporter);
    if (result.error !== undefined) {
      hilog.warn(NETWORK_LOG_DOMAIN, NETWORK_LOG_TAG, 'stage=request_build code=%{public}s', result.error.code ?? 'unknown');
      run.fail(result.error);
      return run;
    }
    if (result.request !== undefined) {
      void this.start(run, result.request, input.selection);
    }
    return run;
  }

  private async start(run: StreamingRun, built: BuiltResponsesRequest, selection: ModelSelection): Promise<void> {
    let credential: string | undefined = undefined;
    try {
      credential = await this.vault.getForRequest(selection.profile.kind);
      if (run.isCancelled()) {
        return;
      }
      if (credential === undefined || credential.trim().length === 0) {
        run.fail(appError('authentication', 'No credential is configured for this model.', false, 'credential_missing'));
        return;
      }
      const request = this.gateway.create();
      run.attach(request);
      if (run.isCancelled()) {
        return;
      }
      request.onHeadersReceive(() => run.headersReceived());
      request.onDataReceive((chunk: ArrayBuffer): void => run.receive(chunk));
      request.onDataEnd((): void => run.end());
      hilog.info(NETWORK_LOG_DOMAIN, NETWORK_LOG_TAG, 'stage=request_start');

      let authorization = 'Bearer ' + credential;
      const statusPromise = request.requestInStream({
        url: built.url,
        body: built.bodyText,
        authorization: authorization,
        connectTimeoutMs: STREAM_CONNECT_TIMEOUT_MS,
        readTimeoutMs: STREAM_READ_TIMEOUT_MS,
        usingCache: false
      });
      authorization = '';
      credential = undefined;
      const status = await statusPromise;
      hilog.info(NETWORK_LOG_DOMAIN, NETWORK_LOG_TAG, 'stage=http_status code=%{public}d', status);
      run.statusReceived(status);
    } catch (error) {
      hilog.warn(
        NETWORK_LOG_DOMAIN,
        NETWORK_LOG_TAG,
        'stage=request_start_failed code=%{public}s',
        numericErrorCode(error)?.toString() ?? 'unknown'
      );
      run.fail(mapStreamFailure(error));
    } finally {
      credential = undefined;
    }
  }
}

function toBuildInput(input: ResponsesStreamInput): ResponsesRequestBuildInput {
  return {
    baseUrl: input.baseUrl,
    selection: input.selection,
    history: input.history,
    currentMessage: input.currentMessage,
    currentImages: input.currentImages,
    webSearchEnabled: input.webSearchEnabled
  };
}

class StreamingRun implements RequestCancellation {
  private readonly observer: ResponseStreamObserver;
  private readonly decoder: ResponsesEventDecoder;
  private readonly unknownReporter: UnknownResponsesEventReporter | undefined;
  private readonly framer: Utf8SseDecoder = new Utf8SseDecoder();
  private request: HttpStreamingRequest | undefined = undefined;
  private destroyed: boolean = false;
  private cancelled: boolean = false;
  private terminal: boolean = false;
  private status: number | undefined = undefined;
  private ended: boolean = false;
  private outputTextDone: boolean = false;
  /** A real Responses lifecycle event permits live SSE events before the delayed status promise settles. */
  private providerLifecycleValidated: boolean = false;
  /** Terminal-frame events remain status-gated so final usage/completion cannot reach UI before a 2xx status. */
  private readonly deferredStatusEvents: Array<ResponseStreamEvent> = [];
  /** Compatibility fallback for a successful stream that omits response.created. */
  private readonly unvalidatedEvents: Array<ResponseStreamEvent> = [];
  private queuedBytes: number = 0;
  private queuedChunks: Array<ArrayBuffer> = [];

  constructor(
    observer: ResponseStreamObserver,
    decoder: ResponsesEventDecoder,
    unknownReporter: UnknownResponsesEventReporter | undefined
  ) {
    this.observer = observer;
    this.decoder = decoder;
    this.unknownReporter = unknownReporter;
  }

  attach(request: HttpStreamingRequest): void {
    if (this.cancelled || this.terminal) {
      request.destroy();
      return;
    }
    this.request = request;
  }

  cancel(): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.cancelled = true;
    this.terminal = true;
    this.clearQueue();
    this.destroyRequest();
    this.observer.onEvent({ kind: 'cancelled' });
  }

  isCancelled(): boolean {
    return this.cancelled;
  }

  headersReceived(): void {
    // Registering this listener before starting is intentional. The status is
    // supplied by requestInStream, and headers are never logged or retained.
  }

  receive(chunk: ArrayBuffer): void {
    // NetworkKit callbacks are asynchronous. After dataEnd, a late data
    // callback cannot belong to the completed byte stream and must not be
    // buffered while the HTTP status promise is still settling.
    if (this.cancelled || this.terminal || this.ended) {
      return;
    }
    if (this.status === undefined) {
      this.receiveBeforeStatus(chunk);
      return;
    }
    if (isSuccessfulStatus(this.status)) {
      this.decodeFrames(this.framer.push(chunk));
    }
  }

  end(): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.ended = true;
    if (this.status !== undefined && isSuccessfulStatus(this.status)) {
      this.finishOpenStream();
    }
  }

  statusReceived(status: number): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.status = status;
    if (!isSuccessfulStatus(status)) {
      const providerError = this.failureFromQueuedChunks();
      this.clearQueue();
      this.fail(providerError === undefined ? mapHttpStatus(status) : providerError);
      return;
    }
    this.clearQueue();
    if (!this.providerLifecycleValidated) {
      // No response.created arrived, so this is a successful compatibility
      // stream. Its safe typed events may now be released in their original
      // order after the status is confirmed.
      for (let index = 0; index < this.unvalidatedEvents.length; index += 1) {
        this.emit(this.unvalidatedEvents[index]);
        if (this.cancelled || this.terminal) {
          return;
        }
      }
      this.unvalidatedEvents.length = 0;
    } else {
      for (let index = 0; index < this.deferredStatusEvents.length; index += 1) {
        this.emit(this.deferredStatusEvents[index]);
        if (this.cancelled || this.terminal) {
          return;
        }
      }
      this.deferredStatusEvents.length = 0;
    }
    if (this.ended && !this.terminal) {
      this.finishOpenStream();
    }
  }

  fail(error: AppError): void {
    if (this.cancelled || this.terminal) {
      return;
    }
    this.terminal = true;
    this.clearQueue();
    this.destroyRequest();
    this.observer.onEvent({ kind: 'failed', error: error });
  }

  private queue(chunk: ArrayBuffer): void {
    const copy = chunk.slice(0);
    const nextBytes = this.queuedBytes + copy.byteLength;
    if (this.queuedChunks.length >= MAX_PRE_STATUS_CHUNKS || nextBytes > MAX_PRE_STATUS_BYTES) {
      this.fail(appError('networkUnavailable', 'The stream started before its status could be confirmed.', true, 'pre_status_overflow'));
      return;
    }
    this.queuedChunks.push(copy);
    this.queuedBytes = nextBytes;
  }

  /**
   * `requestInStream()` can yield its HTTP status after the complete body on
   * API-23/24 devices. Waiting for that promise turns a real SSE reply into a
   * final-only answer. A `response.created`/`response.in_progress` frame is a
   * protocol-level confirmation that subsequent frames belong to Responses;
   * those non-terminal events are safe to forward immediately. Raw/error
   * prefixes stay buffered until the status is known and never reach UI.
   */
  private receiveBeforeStatus(chunk: ArrayBuffer): void {
    if (!this.providerLifecycleValidated) {
      this.queue(chunk);
    }
    this.decodeUnconfirmedFrames(this.framer.push(chunk));
  }

  private decodeUnconfirmedFrames(frames: Array<SseFrame>): void {
    for (let index = 0; index < frames.length; index += 1) {
      if (this.cancelled || this.terminal) {
        return;
      }
      const frame = frames[index];
      if (frame.done) {
        continue;
      }
      const decoded = this.decoder.decode(frame.data, frame.eventName);
      if (decoded.outputTextDone === true) {
        this.outputTextDone = true;
      }
      this.reportUnknownType(decoded.unknownType);
      let terminalFrame = false;
      for (let eventIndex = 0; eventIndex < decoded.events.length; eventIndex += 1) {
        const event = decoded.events[eventIndex];
        if (event.kind === 'completed' || event.kind === 'failed') {
          terminalFrame = true;
          break;
        }
      }
      for (let eventIndex = 0; eventIndex < decoded.events.length; eventIndex += 1) {
        const event = decoded.events[eventIndex];
        if (event.kind === 'started') {
          this.providerLifecycleValidated = true;
          this.unvalidatedEvents.length = 0;
          this.clearQueue();
          this.emit(event);
          continue;
        }
        if (!this.providerLifecycleValidated) {
          this.unvalidatedEvents.push(event);
          continue;
        }
        if (terminalFrame) {
          this.deferredStatusEvents.push(event);
          continue;
        }
        this.emit(event);
        if (this.cancelled || this.terminal) {
          return;
        }
      }
    }
  }

  /** Error bodies are classified in memory only, before their byte buffer is cleared. */
  private failureFromQueuedChunks(): AppError | undefined {
    if (this.queuedChunks.length === 0) {
      return undefined;
    }
    const decoder = util.TextDecoder.create('utf-8', { fatal: false, ignoreBOM: true });
    let body = '';
    for (let index = 0; index < this.queuedChunks.length; index += 1) {
      body += decoder.decodeToString(new Uint8Array(this.queuedChunks[index]), { stream: true });
    }
    body += decoder.decodeToString(new Uint8Array(0), { stream: false });
    return this.decoder.decodeErrorPayload(body);
  }

  private decodeFrames(frames: Array<SseFrame>): void {
    for (let index = 0; index < frames.length; index += 1) {
      if (this.cancelled || this.terminal) {
        return;
      }
      const frame = frames[index];
      if (frame.done) {
        continue;
      }
      const decoded = this.decoder.decode(frame.data, frame.eventName);
      if (decoded.outputTextDone === true) {
        this.outputTextDone = true;
      }
      this.reportUnknownType(decoded.unknownType);
      for (let eventIndex = 0; eventIndex < decoded.events.length; eventIndex += 1) {
        this.emit(decoded.events[eventIndex]);
        if (this.cancelled || this.terminal) {
          return;
        }
      }
    }
  }

  private reportUnknownType(type: string | undefined): void {
    if (type === undefined || this.unknownReporter === undefined) {
      return;
    }
    // Unknown provider events are compatibility information only. A
    // diagnostic sink must never turn one into a chat-stream failure.
    try {
      this.unknownReporter.onUnknownEventType(type);
    } catch (_error) {
      // Deliberately ignore reporter failures: raw payloads are never
      // surfaced and the compatible event stream can continue safely.
    }
  }

  private emit(event: ResponseStreamEvent): void {
    if (event.kind === 'completed') {
      this.terminal = true;
      this.observer.onEvent(event);
      this.destroyRequest();
      return;
    }
    if (event.kind === 'failed') {
      this.terminal = true;
      this.observer.onEvent(event);
      this.destroyRequest();
      return;
    }
    this.observer.onEvent(event);
  }

  private finishOpenStream(): void {
    this.decodeFrames(this.framer.finish());
    if (!this.cancelled && !this.terminal) {
      // Some NetworkKit/device combinations have delivered a fully confirmed
      // output_text.done frame but not the trailing response.completed frame
      // before closing the otherwise successful 2xx response. The former is
      // a typed terminal text signal, unlike an optional [DONE] sentinel.
      if (this.outputTextDone) {
        this.emit({ kind: 'completed' });
        return;
      }
      this.fail(appError('interrupted', 'The connection ended before the response completed.', true, 'stream_closed_early'));
    }
  }

  private clearQueue(): void {
    this.queuedChunks = [];
    this.queuedBytes = 0;
  }

  private destroyRequest(): void {
    if (this.destroyed) {
      return;
    }
    this.destroyed = true;
    const request = this.request;
    this.request = undefined;
    if (request !== undefined) {
      request.destroy();
    }
  }
}

function isSuccessfulStatus(status: number): boolean {
  return status >= 200 && status < 300;
}

export function mapHttpStatus(status: number): AppError {
  if (status === 401 || status === 403) {
    return appError('authentication', 'Authentication failed. Check this model credential.', false, 'http_' + status.toString());
  }
  if (status === 408 || status === 504) {
    return appError('timeout', 'The request timed out. Please retry.', true, 'http_' + status.toString());
  }
  if (status === 429) {
    return appError('rateLimited', 'The service is busy. Please retry shortly.', true, 'http_429');
  }
  if (status === 413) {
    return appError('invalidRequest', 'The image request is too large.', false, 'http_413');
  }
  if (status === 400 || status === 404 || status === 405 || status === 415 || status === 422) {
    return appError('invalidRequest', 'The service rejected this request.', false, 'http_' + status.toString());
  }
  if (status >= 500 && status <= 599) {
    return appError('networkUnavailable', 'The service is temporarily unavailable. Please retry.', true, 'http_' + status.toString());
  }
  return appError('unknown', 'The request could not be completed.', true, 'http_' + status.toString());
}

interface CodedNetworkFailure {
  code?: number | string;
}

export function mapStreamFailure(error: Object): AppError {
  const code = numericErrorCode(error);
  if (code === 2300028) {
    return appError('timeout', 'The request timed out. Please retry.', true, 'network_timeout');
  }
  if (code === 201 || code === 2300094) {
    return appError('authentication', 'Authentication failed. Check this model credential.', false, 'network_auth');
  }
  if (code === 401 || code === 2300001 || code === 2300003 || code === 2300997) {
    return appError('invalidRequest', 'The request configuration is invalid.', false, 'network_invalid');
  }
  if (code === 2300063) {
    return appError('invalidRequest', 'The image request is too large.', false, 'request_body_too_large');
  }
  if (code === 2300027) {
    return appError('invalidRequest', 'The image request exceeds the device memory limit.', false, 'request_memory_limit');
  }
  if (code === 2300026) {
    return appError('invalidRequest', 'The request data could not be read.', false, 'request_data_unavailable');
  }
  if (code === 2300025 || code === 2300018 || code === 2300055 || code === 2300056) {
    return appError('networkUnavailable', 'The request upload was interrupted. Please retry.', true, 'network_upload_failed');
  }
  if (code === 2300052) {
    return appError('networkUnavailable', 'The server returned no response.', true, 'server_no_response');
  }
  if (code === 2300998 || code === 2300005 || code === 2300006 || code === 2300007) {
    return appError('networkUnavailable', 'Unable to reach the service. Check the network and address.', true, 'network_unavailable');
  }
  return appError('unknown', 'The connection could not be completed. Please retry.', true, 'request_start_unknown');
}

function numericErrorCode(error: Object): number | undefined {
  const rawCode = (error as CodedNetworkFailure).code;
  if (typeof rawCode === 'number' && Number.isInteger(rawCode)) {
    return rawCode;
  }
  if (typeof rawCode === 'string' && /^\d+$/.test(rawCode)) {
    const parsed = Number(rawCode);
    return Number.isInteger(parsed) ? parsed : undefined;
  }
  return undefined;
}
