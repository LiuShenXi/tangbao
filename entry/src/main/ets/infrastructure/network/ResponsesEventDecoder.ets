import { AppError, appError } from '../../domain/common/AppError';
import { ResponseStreamEvent, SearchAction, SearchSource, TokenUsage } from '../../domain/chat/ChatEntities';
import { normalizeSearchSource } from '../../domain/chat/SearchSourcePolicy';

type JsonValue = JsonRecord | Array<JsonValue> | string | number | boolean | null;

class JsonRecord {
  readonly fields: Map<string, JsonValue> = new Map<string, JsonValue>();
}

export interface ResponsesDecodeResult {
  events: Array<ResponseStreamEvent>;
  /** Sanitized event type only; callers must never retain the raw payload. */
  unknownType?: string;
  /**
   * A validated output_text.done event was seen. This is intentionally separate
   * from the domain event union because only the transport needs it to handle
   * a clean 2xx close when NetworkKit misses the trailing completion frame.
   */
  outputTextDone?: boolean;
}

/**
 * Sole raw Responses payload boundary. It validates only fields needed by the
 * domain, deliberately ignores reasoning text, and never exposes provider
 * error bodies or unrecognised payload values.
 */
export class ResponsesEventDecoder {
  private readonly messageId: string;
  private started: boolean = false;
  private receivedTextDelta: boolean = false;
  private reasoningVisible: boolean = false;
  private readonly sources: Array<SearchSource> = [];
  private readonly sourceIndexes: Map<string, number> = new Map<string, number>();

  constructor(messageId: string) {
    this.messageId = messageId;
  }

  decode(data: string, eventName?: string): ResponsesDecodeResult {
    const record = parseRecord(data);
    if (record === undefined) {
      return { events: [] };
    }
    const type = readString(record, 'type') ?? safeEventType(eventName);
    if (type === undefined) {
      return { events: [] };
    }
    switch (type) {
      case 'response.created':
      case 'response.in_progress':
        return this.decodeStarted();
      case 'response.output_text.delta':
        return this.decodeTextDelta(record);
      case 'response.output_text.done':
        return this.decodeTextDone(record);
      case 'response.output_item.added':
      case 'response.output_item.done':
        return this.decodeOutputItem(readRecord(record, 'item'));
      case 'response.content_part.added':
      case 'response.content_part.done':
        return this.decodeContentPart(readRecord(record, 'part'));
      case 'response.web_search_call.in_progress':
      case 'response.web_search_call.searching':
      case 'response.web_search_call.opening':
      case 'response.web_search_call.finding':
        return this.decodeWebSearchEvent(record);
      case 'response.web_search_call.completed':
        return this.decodeWebSearchEvent(record);
      case 'response.completed':
        return this.decodeCompleted(record);
      case 'response.failed':
      case 'error':
        return { events: [{ kind: 'failed', error: responseError(record) }] };
      default:
        return { events: [], unknownType: safeEventType(type) };
    }
  }

  private decodeStarted(): ResponsesDecodeResult {
    if (this.started) {
      return { events: [] };
    }
    this.started = true;
    return { events: [{ kind: 'started' }] };
  }

  private decodeTextDelta(record: JsonRecord): ResponsesDecodeResult {
    const delta = readString(record, 'delta');
    if (delta === undefined || delta.length === 0) {
      return { events: [] };
    }
    this.receivedTextDelta = true;
    return { events: [{ kind: 'textDelta', delta: delta }] };
  }

  private decodeTextDone(record: JsonRecord): ResponsesDecodeResult {
    const events: Array<ResponseStreamEvent> = [];
    const text = readString(record, 'text');
    // A few compatible Responses implementations send only the final text on
    // output_text.done. Preserve it exactly once when no delta was received.
    if (!this.receivedTextDelta && text !== undefined && text.length > 0) {
      this.receivedTextDelta = true;
      events.push({ kind: 'textDelta', delta: text });
    }
    const sources = this.addAnnotations(readArray(record, 'annotations'));
    if (sources !== undefined) {
      events.push({ kind: 'searchSources', sources: sources });
    }
    return { events: events, outputTextDone: true };
  }

  private decodeOutputItem(item: JsonRecord | undefined): ResponsesDecodeResult {
    if (item === undefined) {
      return { events: [] };
    }
    const itemType = readString(item, 'type');
    if (itemType === 'reasoning') {
      return this.decodeReasoningStatus();
    }
    if (itemType === 'web_search_call') {
      return this.decodeWebSearchCall(item);
    }
    return this.decodeMessageAnnotations(item);
  }

  private decodeContentPart(part: JsonRecord | undefined): ResponsesDecodeResult {
    if (part === undefined) {
      return { events: [] };
    }
    const partType = readString(part, 'type');
    if (partType === 'reasoning' || partType === 'reasoning_summary') {
      return this.decodeReasoningStatus();
    }
    const sources = this.addAnnotations(readArray(part, 'annotations'));
    return sources === undefined ? { events: [] } : { events: [{ kind: 'searchSources', sources: sources }] };
  }

  private decodeReasoningStatus(): ResponsesDecodeResult {
    if (this.reasoningVisible) {
      return { events: [] };
    }
    this.reasoningVisible = true;
    return { events: [{ kind: 'reasoningStarted' }] };
  }

  private decodeWebSearchCall(record: JsonRecord): ResponsesDecodeResult {
    const events: Array<ResponseStreamEvent> = [];
    const action = readRecord(record, 'action');
    const query = action === undefined ? readString(record, 'query') : readString(action, 'query');
    const actionType = action === undefined ? readString(record, 'action_type') : readString(action, 'type');
    events.push(searchStarted(query, searchAction(actionType)));
    const candidates = action === undefined ? readArray(record, 'sources') : readArray(action, 'sources');
    const sources = this.addSources(candidates);
    if (sources !== undefined) {
      events.push({ kind: 'searchSources', sources: sources });
    }
    return { events: events };
  }

  private decodeWebSearchEvent(record: JsonRecord): ResponsesDecodeResult {
    const item = readRecord(record, 'item');
    return this.decodeWebSearchCall(item === undefined ? record : item);
  }

  private decodeMessageAnnotations(item: JsonRecord): ResponsesDecodeResult {
    let changed = this.addAnnotations(readArray(item, 'annotations')) !== undefined;
    const content = readArray(item, 'content');
    if (content !== undefined) {
      for (let index = 0; index < content.length; index += 1) {
        const part = asRecord(content[index]);
        if (part !== undefined && this.addAnnotations(readArray(part, 'annotations')) !== undefined) {
          changed = true;
        }
      }
    }
    return changed ? { events: [{ kind: 'searchSources', sources: copySources(this.sources) }] } : { events: [] };
  }

  private decodeCompleted(record: JsonRecord): ResponsesDecodeResult {
    const response = readRecord(record, 'response');
    const events: Array<ResponseStreamEvent> = [];
    let sourcesChanged = this.addAnnotations(readArray(record, 'annotations')) !== undefined;
    if (response !== undefined) {
      if (this.addSourcesFromResponseOutput(response)) {
        sourcesChanged = true;
      }
      if (this.addAnnotations(readArray(response, 'annotations')) !== undefined) {
        sourcesChanged = true;
      }
    }
    if (sourcesChanged) {
      events.push({ kind: 'searchSources', sources: copySources(this.sources) });
    }
    const usage = readUsage(response === undefined ? readRecord(record, 'usage') : readRecord(response, 'usage'));
    if (usage !== undefined) {
      events.push({ kind: 'usage', usage: usage });
    }
    events.push({ kind: 'completed' });
    return { events: events };
  }

  private addSourcesFromResponseOutput(response: JsonRecord): boolean {
    const output = readArray(response, 'output');
    if (output === undefined) {
      return false;
    }
    let changed = false;
    for (let index = 0; index < output.length; index += 1) {
      const item = asRecord(output[index]);
      if (item === undefined) {
        continue;
      }
      if (readString(item, 'type') === 'web_search_call') {
        const action = readRecord(item, 'action');
        if (this.addSources(action === undefined ? undefined : readArray(action, 'sources')) !== undefined) {
          changed = true;
        }
      }
      if (this.addAnnotations(readArray(item, 'annotations')) !== undefined) {
        changed = true;
      }
      const content = readArray(item, 'content');
      if (content === undefined) {
        continue;
      }
      for (let contentIndex = 0; contentIndex < content.length; contentIndex += 1) {
        const part = asRecord(content[contentIndex]);
        if (part !== undefined && this.addAnnotations(readArray(part, 'annotations')) !== undefined) {
          changed = true;
        }
      }
    }
    return changed;
  }

  private addSources(candidates: Array<JsonValue> | undefined): Array<SearchSource> | undefined {
    if (candidates === undefined) {
      return undefined;
    }
    let changed = false;
    for (let index = 0; index < candidates.length; index += 1) {
      const source = asRecord(candidates[index]);
      if (source !== undefined && this.addSource(source, undefined, undefined)) {
        changed = true;
      }
    }
    return changed ? copySources(this.sources) : undefined;
  }

  private addAnnotations(annotations: Array<JsonValue> | undefined): Array<SearchSource> | undefined {
    if (annotations === undefined) {
      return undefined;
    }
    let changed = false;
    for (let index = 0; index < annotations.length; index += 1) {
      const annotation = asRecord(annotations[index]);
      if (annotation === undefined || readString(annotation, 'type') !== 'url_citation') {
        continue;
      }
      const range = validCitationRange(readNumber(annotation, 'start_index'), readNumber(annotation, 'end_index'));
      if (this.addSource(annotation, range.start, range.end)) {
        changed = true;
      }
    }
    return changed ? copySources(this.sources) : undefined;
  }

  private addSource(candidate: JsonRecord, citationStart: number | undefined, citationEnd: number | undefined): boolean {
    const rawUrl = readString(candidate, 'url');
    if (rawUrl === undefined) {
      return false;
    }
    const source = normalizeSearchSource(
      this.messageId + '-source-' + (this.sources.length + 1).toString(),
      this.messageId,
      { url: rawUrl, title: readString(candidate, 'title'), citationStart: citationStart, citationEnd: citationEnd }
    );
    if (source === undefined) {
      return false;
    }
    const existingIndex = this.sourceIndexes.get(source.url);
    if (existingIndex !== undefined) {
      const existing = this.sources[existingIndex];
      if (existing.citationStart === undefined && citationStart !== undefined && citationEnd !== undefined) {
        this.sources[existingIndex] = {
          id: existing.id,
          messageId: existing.messageId,
          title: existing.title,
          url: existing.url,
          domain: existing.domain,
          citationStart: citationStart,
          citationEnd: citationEnd
        };
        return true;
      }
      return false;
    }
    this.sourceIndexes.set(source.url, this.sources.length);
    this.sources.push(source);
    return true;
  }

  /** Parses an HTTP error body transiently; raw text never leaves this boundary. */
  decodeErrorPayload(data: string): AppError | undefined {
    const record = parseRecord(data);
    return record === undefined || !hasProviderError(record) ? undefined : responseError(record);
  }
}

function parseRecord(data: string): JsonRecord | undefined {
  try {
    const parsed = new JsonParser(data).parse();
    return asRecord(parsed);
  } catch (_error) {
    return undefined;
  }
}

/** Minimal JSON value parser so strict ArkTS never receives an indexed Object. */
class JsonParser {
  private readonly text: string;
  private position: number = 0;

  constructor(text: string) {
    this.text = text;
  }

  parse(): JsonValue {
    this.skipWhitespace();
    const value = this.parseValue();
    this.skipWhitespace();
    if (this.position !== this.text.length) {
      throw new Error('Malformed JSON');
    }
    return value;
  }

  private parseValue(): JsonValue {
    this.skipWhitespace();
    const character = this.text.charAt(this.position);
    if (character === '{') {
      return this.parseObject();
    }
    if (character === '[') {
      return this.parseArray();
    }
    if (character === '"') {
      return this.parseString();
    }
    if (character === 't') {
      this.parseLiteral('true');
      return true;
    }
    if (character === 'f') {
      this.parseLiteral('false');
      return false;
    }
    if (character === 'n') {
      this.parseLiteral('null');
      return null;
    }
    return this.parseNumber();
  }

  private parseObject(): JsonRecord {
    const record = new JsonRecord();
    this.expect('{');
    this.skipWhitespace();
    if (this.consume('}')) {
      return record;
    }
    while (true) {
      this.skipWhitespace();
      const key = this.parseString();
      this.skipWhitespace();
      this.expect(':');
      const value = this.parseValue();
      record.fields.set(key, value);
      this.skipWhitespace();
      if (this.consume('}')) {
        return record;
      }
      this.expect(',');
    }
  }

  private parseArray(): Array<JsonValue> {
    const values: Array<JsonValue> = [];
    this.expect('[');
    this.skipWhitespace();
    if (this.consume(']')) {
      return values;
    }
    while (true) {
      values.push(this.parseValue());
      this.skipWhitespace();
      if (this.consume(']')) {
        return values;
      }
      this.expect(',');
    }
  }

  private parseString(): string {
    this.expect('"');
    let value = '';
    while (this.position < this.text.length) {
      const character = this.text.charAt(this.position);
      this.position += 1;
      if (character === '"') {
        return value;
      }
      if (character !== '\\') {
        if (character.charCodeAt(0) < 0x20) {
          throw new Error('Malformed JSON');
        }
        value += character;
        continue;
      }
      const escaped = this.text.charAt(this.position);
      this.position += 1;
      switch (escaped) {
        case '"':
        case '\\':
        case '/':
          value += escaped;
          break;
        case 'b':
          value += '\b';
          break;
        case 'f':
          value += '\f';
          break;
        case 'n':
          value += '\n';
          break;
        case 'r':
          value += '\r';
          break;
        case 't':
          value += '\t';
          break;
        case 'u':
          value += this.parseUnicodeEscape();
          break;
        default:
          throw new Error('Malformed JSON');
      }
    }
    throw new Error('Malformed JSON');
  }

  private parseUnicodeEscape(): string {
    if (this.position + 4 > this.text.length) {
      throw new Error('Malformed JSON');
    }
    const hex = this.text.substring(this.position, this.position + 4);
    if (!/^[0-9A-Fa-f]{4}$/.test(hex)) {
      throw new Error('Malformed JSON');
    }
    this.position += 4;
    return String.fromCharCode(parseInt(hex, 16));
  }

  private parseNumber(): number {
    const matched = /^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/.exec(this.text.substring(this.position));
    if (matched === null) {
      throw new Error('Malformed JSON');
    }
    this.position += matched[0].length;
    const value = Number(matched[0]);
    if (!Number.isFinite(value)) {
      throw new Error('Malformed JSON');
    }
    return value;
  }

  private parseLiteral(value: string): void {
    if (this.text.substring(this.position, this.position + value.length) !== value) {
      throw new Error('Malformed JSON');
    }
    this.position += value.length;
  }

  private skipWhitespace(): void {
    while (this.position < this.text.length) {
      const character = this.text.charAt(this.position);
      if (character !== ' ' && character !== '\n' && character !== '\r' && character !== '\t') {
        return;
      }
      this.position += 1;
    }
  }

  private expect(character: string): void {
    if (!this.consume(character)) {
      throw new Error('Malformed JSON');
    }
  }

  private consume(character: string): boolean {
    if (this.text.charAt(this.position) !== character) {
      return false;
    }
    this.position += 1;
    return true;
  }
}

function asRecord(value: JsonValue): JsonRecord | undefined {
  return value instanceof JsonRecord ? value : undefined;
}

function readRecord(record: JsonRecord, field: string): JsonRecord | undefined {
  const value = record.fields.get(field);
  return value === undefined ? undefined : asRecord(value);
}

function readArray(record: JsonRecord, field: string): Array<JsonValue> | undefined {
  const value = record.fields.get(field);
  return value !== undefined && Array.isArray(value) ? value : undefined;
}

function readString(record: JsonRecord, field: string): string | undefined {
  const value = record.fields.get(field);
  return typeof value === 'string' ? value : undefined;
}

function readNumber(record: JsonRecord, field: string): number | undefined {
  const value = record.fields.get(field);
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined;
}

function readUsage(record: JsonRecord | undefined): TokenUsage | undefined {
  if (record === undefined) {
    return undefined;
  }
  const inputTokens = nonNegative(readNumber(record, 'input_tokens'));
  const outputTokens = nonNegative(readNumber(record, 'output_tokens'));
  const totalTokens = nonNegative(readNumber(record, 'total_tokens'));
  if (inputTokens === 0 && outputTokens === 0 && totalTokens === 0) {
    return undefined;
  }
  return { inputTokens: inputTokens, outputTokens: outputTokens, totalTokens: totalTokens };
}

function nonNegative(value: number | undefined): number {
  return value === undefined || value < 0 || !Number.isFinite(value) ? 0 : Math.floor(value);
}

function validCitationRange(start: number | undefined, end: number | undefined): CitationRange {
  if (start === undefined || end === undefined || start < 0 || end < start) {
    return { start: undefined, end: undefined };
  }
  return { start: Math.floor(start), end: Math.floor(end) };
}

interface CitationRange {
  start: number | undefined;
  end: number | undefined;
}

function searchStarted(query: string | undefined, action: SearchAction): ResponseStreamEvent {
  const event: ResponseStreamEvent = { kind: 'searchStarted' };
  event.searchAction = action;
  const safeQuery = safeQueryText(query);
  if (safeQuery !== undefined) {
    event.query = safeQuery;
  }
  return event;
}

function responseError(record: JsonRecord): AppError {
  const response = readRecord(record, 'response');
  const nested = readRecord(record, 'error') ?? (response === undefined ? undefined : readRecord(response, 'error'));
  const errorRecord = nested === undefined ? record : nested;
  const code = safeErrorCode(readString(errorRecord, 'code'));
  if (isExplicitWebSearchIncompatibility(errorRecord, code)) {
    return appError('searchUnsupported', '联网搜索暂不可用，本次回答将不使用联网信息。', false, 'web_search_unsupported');
  }
  if (code === 'rate_limit_exceeded') {
    return appError('rateLimited', 'The service is busy. Please retry shortly.', true, code);
  }
  if (code === 'invalid_request_error' || code === 'invalid_value') {
    return appError('invalidRequest', 'The request was rejected by the service.', false, code);
  }
  if (code === 'authentication_error' || code === 'invalid_api_key') {
    return appError('authentication', 'Authentication failed. Check this model credential.', false, code);
  }
  return appError('unknown', 'The response could not be completed.', true, code);
}

function hasProviderError(record: JsonRecord): boolean {
  const response = readRecord(record, 'response');
  return readRecord(record, 'error') !== undefined || (response !== undefined && readRecord(response, 'error') !== undefined);
}

function isExplicitWebSearchIncompatibility(record: JsonRecord, code: string | undefined): boolean {
  if (code === 'web_search_unsupported' || code === 'unsupported_web_search' || code === 'tool_not_supported' || code === 'unsupported_tool') {
    return true;
  }
  const type = safeErrorCode(readString(record, 'type'));
  const invalidRequest = code === 'invalid_request_error' || code === 'invalid_value' || code === 'unsupported_parameter' || type === 'invalid_request_error';
  if (!invalidRequest) {
    return false;
  }
  const parameter = readString(record, 'param');
  if (parameter === 'tools' || parameter === 'tool_choice' || parameter === 'include' || parameter === 'web_search') {
    return true;
  }
  // Some compatible providers omit `param`. Inspect the error only to derive
  // this fixed category, then discard it with the raw provider payload.
  const message = readString(record, 'message');
  if (message === undefined) {
    return false;
  }
  const lower = message.toLowerCase();
  const referencesWebSearch = lower.indexOf('web_search') >= 0 || lower.indexOf('web search') >= 0;
  return referencesWebSearch && (
    lower.indexOf('unsupported') >= 0 || lower.indexOf('not supported') >= 0 || lower.indexOf('invalid tool') >= 0
  );
}

function safeEventType(value: string | undefined): string | undefined {
  if (value === undefined || value.length === 0 || value.length > 120 || !/^[A-Za-z0-9._-]+$/.test(value)) {
    return undefined;
  }
  return value;
}

function safeErrorCode(value: string | undefined): string | undefined {
  if (value === undefined || value.length === 0 || value.length > 80 || !/^[A-Za-z0-9._-]+$/.test(value)) {
    return undefined;
  }
  return value;
}

function safeQueryText(value: string | undefined): string | undefined {
  if (value === undefined) {
    return undefined;
  }
  const compact = value.replace(/[\u0000-\u001f\u007f]/g, ' ').trim();
  return compact.length === 0 ? undefined : compact.substring(0, 240);
}

function searchAction(value: string | undefined): SearchAction {
  if (value === 'open_page' || value === 'open') {
    return 'openPage';
  }
  if (value === 'find' || value === 'find_in_page' || value === 'find_page') {
    return 'findPage';
  }
  return 'search';
}

function copySources(sources: Array<SearchSource>): Array<SearchSource> {
  const result: Array<SearchSource> = [];
  for (let index = 0; index < sources.length; index += 1) {
    const source = sources[index];
    const copy: SearchSource = {
      id: source.id,
      messageId: source.messageId,
      title: source.title,
      url: source.url,
      domain: source.domain
    };
    if (source.citationStart !== undefined && source.citationEnd !== undefined) {
      copy.citationStart = source.citationStart;
      copy.citationEnd = source.citationEnd;
    }
    result.push(copy);
  }
  return result;
}
