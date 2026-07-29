import {
  Attachment,
  AttachmentOrigin,
  ChatMessage,
  ChatSession,
  MessageRole,
  MessageStatus,
  SearchSource,
  ToolActivity,
  ToolActivityKind,
  ToolActivityStatus
} from '../../domain/chat/ChatEntities';
import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';

/** Values supported by the narrow SQL boundary used by this feature. */
export type SqlValue = string | number | null;
export type PersistenceRow = Map<string, SqlValue>;

/**
 * The testable persistence boundary. It deliberately exposes neither an RDB
 * ResultSet nor filesystem API to application and UI layers.
 */
export interface PersistenceGateway {
  execute(sql: string, args?: Array<SqlValue>): Promise<void>;
  query(sql: string, args?: Array<SqlValue>): Promise<Array<PersistenceRow>>;
  write<T>(operation: () => Promise<T>): Promise<T>;
  transaction<T>(operation: () => Promise<T>): Promise<T>;
}

export interface AttachmentFileGateway {
  remove(relativePath: string): Promise<void>;
}

/** Stable diagnostics only: native exception strings are intentionally discarded. */
export class PersistenceFailure extends Error {
  readonly code: 'storage_failure' | 'migration_unsupported' | 'invalid_row' | 'invalid_attachment_path';

  constructor(code: 'storage_failure' | 'migration_unsupported' | 'invalid_row' | 'invalid_attachment_path') {
    super(messageForPersistenceFailure(code));
    this.code = code;
  }
}

function messageForPersistenceFailure(
  code: 'storage_failure' | 'migration_unsupported' | 'invalid_row' | 'invalid_attachment_path'
): string {
  switch (code) {
    case 'migration_unsupported':
      return 'Local chat data needs a supported app update before it can be opened.';
    case 'invalid_attachment_path':
      return 'An attachment path is outside this app’s private storage.';
    case 'invalid_row':
      return 'Local chat data could not be read safely.';
    default:
      return 'Local chat data is temporarily unavailable.';
  }
}

export const TANGBAO_DATABASE_NAME: string = 'tangbao-chat.db';
export const TANGBAO_SCHEMA_VERSION: number = 7;
export const ATTACHMENTS_DIRECTORY: string = 'attachments';
export const DRAFT_CHECKPOINT_DELAY_MS: number = 750;

export const SCHEMA_V1_SQL: Array<string> = [
  `CREATE TABLE IF NOT EXISTS sessions (
    id TEXT PRIMARY KEY NOT NULL,
    title TEXT NOT NULL,
    model_kind TEXT NOT NULL CHECK (model_kind IN ('terra', 'sol', 'grok')),
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS messages (
    id TEXT PRIMARY KEY NOT NULL,
    session_id TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
    text TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('pending', 'streaming', 'completed', 'failed', 'cancelled', 'interrupted')),
    model_kind TEXT NULL CHECK (model_kind IN ('terra', 'sol', 'grok')),
    model_id TEXT NULL,
    reasoning_effort TEXT NULL CHECK (reasoning_effort IN ('medium', 'high', 'xhigh')),
    input_tokens INTEGER NULL,
    output_tokens INTEGER NULL,
    total_tokens INTEGER NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS attachments (
    id TEXT PRIMARY KEY NOT NULL,
    message_id TEXT NOT NULL,
    origin TEXT NOT NULL CHECK (origin IN ('photo', 'camera')),
    mime_type TEXT NOT NULL,
    normalized_path TEXT NOT NULL,
    created_at INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS search_sources (
    id TEXT PRIMARY KEY NOT NULL,
    message_id TEXT NOT NULL,
    title TEXT NOT NULL,
    url TEXT NOT NULL,
    domain TEXT NOT NULL,
    citation_start INTEGER NULL,
    citation_end INTEGER NULL
  )`,
  `CREATE TABLE IF NOT EXISTS tool_activities (
    id TEXT PRIMARY KEY NOT NULL,
    message_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('webSearch')),
    display_text TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('started', 'completed', 'failed')),
    created_at INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS attachment_cleanup (
    local_path TEXT PRIMARY KEY NOT NULL,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    next_attempt_at INTEGER NOT NULL,
    created_at INTEGER NOT NULL
  )`,
  'CREATE INDEX IF NOT EXISTS idx_sessions_updated_at ON sessions(updated_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_messages_session_created_at ON messages(session_id, created_at)',
  'CREATE INDEX IF NOT EXISTS idx_attachments_message_id ON attachments(message_id)',
  'CREATE INDEX IF NOT EXISTS idx_search_sources_message_id ON search_sources(message_id)',
  'CREATE INDEX IF NOT EXISTS idx_tool_activities_message_id ON tool_activities(message_id)',
  'CREATE INDEX IF NOT EXISTS idx_attachment_cleanup_due ON attachment_cleanup(next_attempt_at)'
];

/** Adds an opaque active-run owner without putting a provider response ID in local storage. */
export const SCHEMA_V2_SQL: Array<string> = [
  'ALTER TABLE messages ADD COLUMN stream_owner TEXT'
];

/**
 * Adds bounded-image presentation metadata without changing a pre-existing
 * file path or rebuilding local chat history. Zero dimensions identify legacy
 * records that pre-date normalisation; all newly written attachments are > 0.
 */
export const SCHEMA_V3_SQL: Array<string> = [
  'ALTER TABLE attachments ADD COLUMN thumbnail_path TEXT NULL',
  'ALTER TABLE attachments ADD COLUMN width INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE attachments ADD COLUMN height INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE attachments ADD COLUMN byte_size INTEGER NOT NULL DEFAULT 0'
];

/**
 * Relay delivery metadata is additive. It binds only turns created by the
 * relay release; legacy rows are neither altered into relay jobs nor uploaded.
 */
export const SCHEMA_V4_SQL: Array<string> = [
  'ALTER TABLE messages ADD COLUMN reasoning_summary TEXT NULL',
  `CREATE TABLE IF NOT EXISTS relay_jobs (
    assistant_message_id TEXT PRIMARY KEY NOT NULL,
    client_turn_id TEXT NOT NULL UNIQUE,
    relay_job_id TEXT NULL UNIQUE,
    profile_revision INTEGER NOT NULL,
    state TEXT NOT NULL CHECK (state IN ('submitting', 'queued', 'running', 'completed', 'failed', 'cancelled')),
    last_applied_seq INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )`,
  'CREATE INDEX IF NOT EXISTS idx_relay_jobs_recovery ON relay_jobs(state, relay_job_id, updated_at)'
];

/**
 * Relay v5 persists the request association, upload identities, and local
 * acknowledgement marker. These records contain opaque identifiers only; no
 * key, token, prompt, provider frame, or image bytes enter RDB.
 */
export const SCHEMA_V5_SQL: Array<string> = [
  'ALTER TABLE relay_jobs ADD COLUMN user_message_id TEXT NULL',
  "ALTER TABLE relay_jobs ADD COLUMN upload_ids TEXT NOT NULL DEFAULT ''",
  'ALTER TABLE relay_jobs ADD COLUMN acknowledged_at INTEGER NULL',
  'CREATE INDEX IF NOT EXISTS idx_relay_jobs_ack_pending ON relay_jobs(acknowledged_at, state, updated_at)'
];

/**
 * Early v5 installs predate the Grok profile and constrain session/message
 * model kinds to Terra/Sol. SQLite cannot widen a CHECK in place, so rebuild
 * only those two tables inside the schema transaction, copy every row, then
 * recreate their indexes. The database itself and all chat history remain.
 */
export const SCHEMA_V6_SQL: Array<string> = [
  'ALTER TABLE sessions RENAME TO sessions_v5',
  'ALTER TABLE messages RENAME TO messages_v5',
  `CREATE TABLE sessions (
    id TEXT PRIMARY KEY NOT NULL,
    title TEXT NOT NULL,
    model_kind TEXT NOT NULL CHECK (model_kind IN ('terra', 'sol', 'grok')),
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )`,
  `CREATE TABLE messages (
    id TEXT PRIMARY KEY NOT NULL,
    session_id TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
    text TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('pending', 'streaming', 'completed', 'failed', 'cancelled', 'interrupted')),
    model_kind TEXT NULL CHECK (model_kind IN ('terra', 'sol', 'grok')),
    model_id TEXT NULL,
    reasoning_effort TEXT NULL CHECK (reasoning_effort IN ('medium', 'high', 'xhigh')),
    input_tokens INTEGER NULL,
    output_tokens INTEGER NULL,
    total_tokens INTEGER NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    stream_owner TEXT NULL,
    reasoning_summary TEXT NULL
  )`,
  'INSERT INTO sessions (id, title, model_kind, created_at, updated_at) SELECT id, title, model_kind, created_at, updated_at FROM sessions_v5',
  'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, input_tokens, output_tokens, total_tokens, created_at, updated_at, stream_owner, reasoning_summary) SELECT id, session_id, role, text, status, model_kind, model_id, reasoning_effort, input_tokens, output_tokens, total_tokens, created_at, updated_at, stream_owner, reasoning_summary FROM messages_v5',
  'DROP TABLE messages_v5',
  'DROP TABLE sessions_v5',
  'CREATE INDEX IF NOT EXISTS idx_sessions_updated_at ON sessions(updated_at DESC)',
  'CREATE INDEX IF NOT EXISTS idx_messages_session_created_at ON messages(session_id, created_at)'
];

/**
 * A local Stop can arrive before the create-job response. Persist its intent
 * separately from relay terminal state so recovery never resubmits that turn.
 */
export const SCHEMA_V7_SQL: Array<string> = [
  'ALTER TABLE relay_jobs ADD COLUMN cancel_requested INTEGER NOT NULL DEFAULT 0'
];

/**
 * Validates a path before it is persisted or resolved. Database paths are
 * always relative to context.filesDir and confined to attachments/.
 */
export function validateAttachmentRelativePath(value: string): string {
  if (value.length === 0 || value !== value.trim()) {
    throw new PersistenceFailure('invalid_attachment_path');
  }
  const lower = value.toLowerCase();
  if (
    value.startsWith('/') || value.startsWith('\\') || value.indexOf('\\') >= 0 ||
    /^[A-Za-z]:/.test(value) || lower.indexOf('://') >= 0 || lower.startsWith('data:') || lower.startsWith('file:')
  ) {
    throw new PersistenceFailure('invalid_attachment_path');
  }
  const parts = value.split('/');
  if (parts.length !== 3 || parts[0] !== ATTACHMENTS_DIRECTORY) {
    throw new PersistenceFailure('invalid_attachment_path');
  }
  for (let index = 0; index < parts.length; index += 1) {
    if (parts[index].length === 0 || parts[index] === '.' || parts[index] === '..') {
      throw new PersistenceFailure('invalid_attachment_path');
    }
  }
  return value;
}

export function toSessionRow(session: ChatSession): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', session.id);
  row.set('title', session.title);
  row.set('model_kind', session.modelKind);
  row.set('created_at', session.createdAt);
  row.set('updated_at', session.updatedAt);
  return row;
}

export function toMessageRow(message: ChatMessage): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', message.id);
  row.set('session_id', message.sessionId);
  row.set('role', message.role);
  row.set('text', message.text);
  row.set('status', message.status);
  row.set('model_kind', message.modelKind === undefined ? null : message.modelKind);
  row.set('model_id', message.modelId === undefined ? null : message.modelId);
  row.set('reasoning_effort', message.reasoningEffort === undefined ? null : message.reasoningEffort);
  row.set('reasoning_summary', message.reasoningSummary === undefined ? null : message.reasoningSummary);
  row.set('input_tokens', nullableUsage(message.inputTokens));
  row.set('output_tokens', nullableUsage(message.outputTokens));
  row.set('total_tokens', nullableUsage(message.totalTokens));
  row.set('created_at', message.createdAt);
  row.set('updated_at', message.updatedAt);
  return row;
}

export function toAttachmentRow(attachment: Attachment): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', attachment.id);
  row.set('message_id', attachment.messageId);
  row.set('origin', attachment.origin);
  row.set('mime_type', attachment.mimeType);
  row.set('normalized_path', validateAttachmentRelativePath(attachment.normalizedPath));
  row.set('thumbnail_path', attachment.thumbnailPath === undefined ? null : validateAttachmentRelativePath(attachment.thumbnailPath));
  row.set('width', attachment.width);
  row.set('height', attachment.height);
  row.set('byte_size', attachment.byteSize);
  row.set('created_at', attachment.createdAt);
  return row;
}

export function toSearchSourceRow(source: SearchSource): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', source.id);
  row.set('message_id', source.messageId);
  row.set('title', source.title);
  row.set('url', source.url);
  row.set('domain', source.domain);
  row.set('citation_start', source.citationStart === undefined ? null : source.citationStart);
  row.set('citation_end', source.citationEnd === undefined ? null : source.citationEnd);
  return row;
}

export function toToolActivityRow(activity: ToolActivity): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', activity.id);
  row.set('message_id', activity.messageId);
  row.set('kind', activity.kind);
  row.set('display_text', activity.displayText);
  row.set('status', activity.status);
  row.set('created_at', activity.createdAt);
  return row;
}

export function mapSessionRow(row: PersistenceRow): ChatSession {
  return {
    id: requiredString(row, 'id'),
    title: requiredString(row, 'title'),
    modelKind: modelKind(row, 'model_kind', false)!,
    createdAt: requiredNumber(row, 'created_at'),
    updatedAt: requiredNumber(row, 'updated_at')
  };
}

export function mapMessageRow(row: PersistenceRow): ChatMessage {
  return {
    id: requiredString(row, 'id'),
    sessionId: requiredString(row, 'session_id'),
    role: messageRole(row, 'role'),
    text: requiredString(row, 'text'),
    status: messageStatus(row, 'status'),
    modelKind: modelKind(row, 'model_kind', true),
    modelId: optionalString(row, 'model_id'),
    reasoningEffort: reasoningEffort(row, 'reasoning_effort'),
    reasoningSummary: optionalSummary(row, 'reasoning_summary'),
    inputTokens: optionalNumber(row, 'input_tokens'),
    outputTokens: optionalNumber(row, 'output_tokens'),
    totalTokens: optionalNumber(row, 'total_tokens'),
    createdAt: requiredNumber(row, 'created_at'),
    updatedAt: requiredNumber(row, 'updated_at')
  };
}

export function mapAttachmentRow(row: PersistenceRow): Attachment {
  return {
    id: requiredString(row, 'id'),
    messageId: requiredString(row, 'message_id'),
    origin: attachmentOrigin(row, 'origin'),
    mimeType: requiredString(row, 'mime_type'),
    normalizedPath: validateAttachmentRelativePath(requiredString(row, 'normalized_path')),
    thumbnailPath: optionalAttachmentPath(row, 'thumbnail_path'),
    width: requiredNumber(row, 'width'),
    height: requiredNumber(row, 'height'),
    byteSize: requiredNumber(row, 'byte_size'),
    createdAt: requiredNumber(row, 'created_at')
  };
}

export function mapSearchSourceRow(row: PersistenceRow): SearchSource {
  return {
    id: requiredString(row, 'id'),
    messageId: requiredString(row, 'message_id'),
    title: requiredString(row, 'title'),
    url: requiredString(row, 'url'),
    domain: requiredString(row, 'domain'),
    citationStart: optionalNumber(row, 'citation_start'),
    citationEnd: optionalNumber(row, 'citation_end')
  };
}

export function mapToolActivityRow(row: PersistenceRow): ToolActivity {
  return {
    id: requiredString(row, 'id'),
    messageId: requiredString(row, 'message_id'),
    kind: toolActivityKind(row, 'kind'),
    displayText: requiredString(row, 'display_text'),
    status: toolActivityStatus(row, 'status'),
    createdAt: requiredNumber(row, 'created_at')
  };
}

function nullableUsage(value: number | undefined): number | null {
  if (value === undefined || value < 0 || value >= Number.POSITIVE_INFINITY) {
    return null;
  }
  return value;
}

function requiredString(row: PersistenceRow, name: string): string {
  const value = row.get(name);
  if (typeof value !== 'string') {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}

function optionalString(row: PersistenceRow, name: string): string | undefined {
  const value = row.get(name);
  if (value === null || value === undefined) {
    return undefined;
  }
  if (typeof value !== 'string') {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}

function requiredNumber(row: PersistenceRow, name: string): number {
  const value = row.get(name);
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}

function optionalNumber(row: PersistenceRow, name: string): number | undefined {
  const value = row.get(name);
  if (value === null || value === undefined) {
    return undefined;
  }
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}

function modelKind(row: PersistenceRow, name: string, nullable: boolean): ModelKind | undefined {
  const value = row.get(name);
  if (value === null || value === undefined) {
    if (nullable) {
      return undefined;
    }
    throw new PersistenceFailure('invalid_row');
  }
  if (value === 'terra' || value === 'sol' || value === 'grok') {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}

function reasoningEffort(row: PersistenceRow, name: string): ReasoningEffort | undefined {
  const value = row.get(name);
  if (value === null || value === undefined) {
    return undefined;
  }
  if (value === 'medium' || value === 'high' || value === 'xhigh') {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}

function messageRole(row: PersistenceRow, name: string): MessageRole {
  const value = row.get(name);
  if (value === 'user' || value === 'assistant') {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}

function messageStatus(row: PersistenceRow, name: string): MessageStatus {
  const value = row.get(name);
  if (
    value === 'pending' || value === 'streaming' || value === 'completed' ||
    value === 'failed' || value === 'cancelled' || value === 'interrupted'
  ) {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}

function attachmentOrigin(row: PersistenceRow, name: string): AttachmentOrigin {
  const value = row.get(name);
  if (value === 'photo' || value === 'camera') {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}

function optionalAttachmentPath(row: PersistenceRow, name: string): string | undefined {
  const value = optionalString(row, name);
  return value === undefined ? undefined : validateAttachmentRelativePath(value);
}

function optionalSummary(row: PersistenceRow, name: string): string | undefined {
  const value = optionalString(row, name);
  if (value === undefined) {
    return undefined;
  }
  if (value.length > 4096) {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}

function toolActivityKind(row: PersistenceRow, name: string): ToolActivityKind {
  if (row.get(name) === 'webSearch') {
    return 'webSearch';
  }
  throw new PersistenceFailure('invalid_row');
}

function toolActivityStatus(row: PersistenceRow, name: string): ToolActivityStatus {
  const value = row.get(name);
  if (value === 'started' || value === 'completed' || value === 'failed') {
    return value;
  }
  throw new PersistenceFailure('invalid_row');
}
