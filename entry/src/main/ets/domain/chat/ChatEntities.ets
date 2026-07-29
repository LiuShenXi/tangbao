import { AppError } from '../common/AppError';
import { ModelKind, ReasoningEffort } from '../model/ModelProfile';

export type MessageRole = 'user' | 'assistant';
export type MessageStatus = 'pending' | 'streaming' | 'completed' | 'failed' | 'cancelled' | 'interrupted';
export type AttachmentOrigin = 'photo' | 'camera';

export interface ChatSession {
  id: string;
  title: string;
  /** The model selected for the next request in this session. */
  modelKind: ModelKind;
  createdAt: number;
  updatedAt: number;
}

export interface ChatMessage {
  id: string;
  sessionId: string;
  role: MessageRole;
  text: string;
  status: MessageStatus;
  /** The model that actually produced this message, retained across switches. */
  modelKind?: ModelKind;
  /** The exact historical provider model identifier used for an assistant response. */
  modelId?: string;
  reasoningEffort?: ReasoningEffort;
  /** Bounded relay-approved reasoning summary. Raw hidden reasoning is never stored. */
  reasoningSummary?: string;
  /** Provider usage is absent until a response completes. */
  inputTokens?: number;
  outputTokens?: number;
  totalTokens?: number;
  createdAt: number;
  updatedAt: number;
}

/**
 * A validated image held only while the composer draft is being assembled.
 * It deliberately has no picker URI, original name, base64, or message ID.
 */
export interface NormalizedImage {
  id: string;
  origin: AttachmentOrigin;
  mimeType: string;
  normalizedPath: string;
  thumbnailPath?: string;
  width: number;
  height: number;
  byteSize: number;
  createdAt: number;
}

/**
 * Persistent attachment metadata only. A normalised local file is referenced
 * by path; base64 request payloads never belong in a domain record.
 */
export interface Attachment extends NormalizedImage {
  messageId: string;
}

export interface SearchSource {
  id: string;
  messageId: string;
  title: string;
  url: string;
  domain: string;
  citationStart?: number;
  citationEnd?: number;
}

/** A concise, user-safe tool lifecycle summary. Raw provider tool payloads are never retained. */
export type ToolActivityKind = 'webSearch';
export type ToolActivityStatus = 'started' | 'completed' | 'failed';

export interface ToolActivity {
  id: string;
  messageId: string;
  kind: ToolActivityKind;
  displayText: string;
  status: ToolActivityStatus;
  createdAt: number;
}

export interface TokenUsage {
  inputTokens: number;
  outputTokens: number;
  totalTokens: number;
}

export type ResponseStreamEventKind =
  | 'started'
  | 'textDelta'
  | 'reasoningStarted'
  | 'generationStarted'
  | 'searchStarted'
  | 'searchSources'
  | 'usage'
  | 'completed'
  | 'cancelled'
  | 'failed';

export type SearchAction = 'search' | 'openPage' | 'findPage';

/**
 * ArkTS does not permit object-literal union declarations. This single
 * interface keeps the event vocabulary closed while remaining compatible with
 * its static compiler; decoder construction validates required fields per kind.
 */
export interface ResponseStreamEvent {
  kind: ResponseStreamEventKind;
  delta?: string;
  query?: string;
  searchAction?: SearchAction;
  sources?: Array<SearchSource>;
  usage?: TokenUsage;
  error?: AppError;
}
