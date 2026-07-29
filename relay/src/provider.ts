import type { RelayEventWithoutSequence, SafeRelayError } from './contracts.js';

// Responses-compatible providers can put an entire `response.completed`
// envelope in one SSE frame. 512 KiB accepts these production terminal
// envelopes while capping an unfinished trailing-frame buffer at 1 MiB.
const MAX_FRAME_BYTES = 512 * 1024;
const MAX_BUFFERED_BYTES = 1_024 * 1_024;

/**
 * A clean upstream close still fails the stream when it leaves a partial SSE
 * frame buffered. The worker can safely classify this local decoder signal
 * without inspecting an arbitrary native error message.
 */
export class SseTruncatedError extends Error {
  public constructor() {
    super('sse_truncated');
    this.name = 'SseTruncatedError';
  }
}

/**
 * The decoder rejects an oversized provider frame without retaining or
 * reporting its content. The worker maps this known local boundary signal to
 * a fixed terminal code.
 */
export class SseFrameTooLargeError extends Error {
  public constructor() {
    super('sse_frame_too_large');
    this.name = 'SseFrameTooLargeError';
  }
}

export async function* sseDataFrames(body: AsyncIterable<unknown>): AsyncGenerator<string> {
  const decoder = new TextDecoder();
  let buffered = '';
  for await (const chunk of body) {
    if (!(chunk instanceof Uint8Array)) throw new Error('sse_chunk_invalid');
    buffered += decoder.decode(chunk, { stream: true });
    let boundary = frameBoundary(buffered);
    while (boundary !== undefined) {
      const frame = buffered.slice(0, boundary.start);
      buffered = buffered.slice(boundary.end);
      if (Buffer.byteLength(frame, 'utf8') > MAX_FRAME_BYTES) throw new SseFrameTooLargeError();
      const data = frame.split(/\r?\n/)
        .filter((line) => line.startsWith('data:'))
        .map((line) => line.slice(5).trimStart())
        .join('\n');
      if (data.length > 0) yield data;
      boundary = frameBoundary(buffered);
    }
    // Network chunks are not SSE frames: a single chunk may legally contain
    // several valid frames. Limit only the residual that has no delimiter yet.
    if (Buffer.byteLength(buffered, 'utf8') > MAX_BUFFERED_BYTES) throw new SseFrameTooLargeError();
  }
  buffered += decoder.decode();
  if (buffered.trim().length > 0) throw new SseTruncatedError();
}

export class ProviderEventDecoder {
  private phase: 'preparing' | 'reasoning' | 'searching' | 'generating' = 'preparing';
  private sawOutputTextDone = false;
  private sawDoneMarker = false;
  private sawTextDelta = false;

  public decode(frame: string): RelayEventWithoutSequence[] {
    if (frame === '[DONE]') {
      this.sawDoneMarker = true;
      return [];
    }
    let value: unknown;
    try {
      value = JSON.parse(frame);
    } catch {
      return [];
    }
    if (!isRecord(value) || typeof value.type !== 'string') return [];
    switch (value.type) {
      case 'response.created':
      case 'response.in_progress':
        return this.toPhase('preparing');
      // This upstream event is not an approved safe-summary contract. It can
      // contain chain-of-thought-like content, so deliberately neither retain
      // it nor turn it into a normalized event. The phase is still useful,
      // typed progress and never exposes provider text.
      case 'response.reasoning_summary_text.delta':
        return this.toPhase('reasoning');
      case 'response.output_text.delta': {
        const delta = stringField(value, 'delta', 8_000);
        if (delta === undefined) return [];
        this.sawTextDelta = true;
        return [...this.toPhase('generating'), { type: 'text_delta', delta }];
      }
      case 'response.output_text.done': {
        this.sawOutputTextDone = true;
        // Some Responses-compatible providers supply the complete text only
        // here. Do not duplicate a response already assembled from deltas.
        const text = stringField(value, 'text', 8_000);
        if (this.sawTextDelta || text === undefined) return [];
        this.sawTextDelta = true;
        return [...this.toPhase('generating'), { type: 'text_delta', delta: text }];
      }
      case 'response.web_search_call.in_progress': {
        const query = safeSearchQuery(value);
        return [
          ...this.toPhase('searching'),
          {
            type: 'tool_activity',
            kind: 'webSearch',
            status: 'started',
            displayText: query === undefined ? '正在搜索网络' : '正在搜索：' + query
          }
        ];
      }
      case 'response.web_search_call.completed': {
        const sources = safeSources(value.sources);
        const displayText = sources.length > 0
          ? '网络搜索完成，找到 ' + sources.length.toString() + ' 个来源'
          : '网络搜索完成';
        return sources.length === 0
          ? [{ type: 'tool_activity', kind: 'webSearch', status: 'completed', displayText }]
          : [{ type: 'tool_activity', kind: 'webSearch', status: 'completed', displayText }, { type: 'sources', sources }];
      }
      case 'response.completed':
        return [{ type: 'terminal', status: 'completed', ...safeUsage(value.response) }];
      case 'response.failed':
      case 'error':
        return [{ type: 'terminal', status: 'failed', code: 'upstream_protocol_error', retryable: true }];
      default:
        return [];
    }
  }

  /**
   * `response.completed` remains authoritative. A small Responses-compatible
   * subset closes with an explicit output-text completion followed by `[DONE]`
   * instead, which is also sufficient to prove a complete textual response.
   */
  public finish(): RelayEventWithoutSequence[] {
    return this.sawDoneMarker && this.sawOutputTextDone
      ? [{ type: 'terminal', status: 'completed' }]
      : [];
  }

  private toPhase(next: 'preparing' | 'reasoning' | 'searching' | 'generating'): RelayEventWithoutSequence[] {
    if (this.phase === next) return [];
    this.phase = next;
    return [{ type: 'phase', phase: next }];
  }
}

export function providerError(code: SafeRelayError['code'], retryable: boolean): SafeRelayError {
  return { code, retryable };
}

function frameBoundary(value: string): { start: number; end: number } | undefined {
  const crlf = value.indexOf('\r\n\r\n');
  const lf = value.indexOf('\n\n');
  if (crlf < 0 && lf < 0) return undefined;
  if (crlf >= 0 && (lf < 0 || crlf <= lf)) return { start: crlf, end: crlf + 4 };
  return { start: lf, end: lf + 2 };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function stringField(value: Record<string, unknown>, name: string, max: number): string | undefined {
  const field = value[name];
  if (typeof field !== 'string' || field.length === 0 || field.length > max || !hasSafeTextControls(field)) return undefined;
  return field;
}

/**
 * A progress label may quote only the documented web-search query field. No
 * provider metadata is serialized, and URL-looking values are not useful or
 * safe for this surface. The contract stays byte-bounded for relay replay.
 */
function safeSearchQuery(value: Record<string, unknown>): string | undefined {
  const action = isRecord(value.action) ? value.action : undefined;
  const candidate = action === undefined ? value.query : action.query;
  if (typeof candidate !== 'string') return undefined;
  const query = candidate.trim();
  if (query.length === 0 || Buffer.byteLength(query, 'utf8') > 160 || !hasSafeTextControls(query)) return undefined;
  if (/\b(?:https?|ftp):\/\//i.test(query) || /\bwww\./i.test(query)) return undefined;
  return query;
}

function safeUsage(response: unknown): { inputTokens?: number; outputTokens?: number; totalTokens?: number } | undefined {
  if (!isRecord(response) || !isRecord(response.usage)) return undefined;
  const usage = response.usage;
  const inputTokens = safeToken(usage.input_tokens);
  const outputTokens = safeToken(usage.output_tokens);
  const totalTokens = safeToken(usage.total_tokens);
  if (inputTokens === undefined && outputTokens === undefined && totalTokens === undefined) return undefined;
  return {
    ...(inputTokens === undefined ? {} : { inputTokens }),
    ...(outputTokens === undefined ? {} : { outputTokens }),
    ...(totalTokens === undefined ? {} : { totalTokens })
  };
}

function safeToken(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0 && value <= 10_000_000 ? value : undefined;
}

function safeSources(value: unknown): Array<{ title: string; url: string }> {
  if (!Array.isArray(value)) return [];
  const sources: Array<{ title: string; url: string }> = [];
  for (const item of value) {
    if (!isRecord(item) || typeof item.title !== 'string' || typeof item.url !== 'string' || item.title.length === 0 || item.title.length > 200) continue;
    try {
      const url = new URL(item.url);
      if (url.protocol !== 'https:' || url.username !== '' || url.password !== '' || url.hash !== '') continue;
      sources.push({ title: item.title, url: url.toString() });
      if (sources.length === 8) break;
    } catch {
      // Invalid provider fields are discarded at the decoder boundary.
    }
  }
  return sources;
}

function hasSafeTextControls(value: string): boolean {
  return [...value].every((character) => {
    const code = character.charCodeAt(0);
    return code === 9 || code === 10 || code === 13 || (code >= 32 && code !== 127);
  });
}
