import {
  Attachment,
  ChatMessage,
  ChatSession,
  SearchSource,
  ToolActivity
} from '../../domain/chat/ChatEntities';
import { ChatRepositoryPort } from '../../domain/ports/ChatPorts';
import { AttachmentCleanupWorker } from './AttachmentCleanupWorker';
import { AssistantDraftWriter } from './DraftCheckpointController';
import {
  mapAttachmentRow,
  mapMessageRow,
  mapSearchSourceRow,
  mapSessionRow,
  mapToolActivityRow,
  PersistenceFailure,
  PersistenceGateway,
  PersistenceRow,
  SqlValue,
  toAttachmentRow,
  toMessageRow,
  toSearchSourceRow,
  toSessionRow,
  toToolActivityRow,
  validateAttachmentRelativePath
} from './PersistenceContracts';

export interface LoadedChatSession {
  session: ChatSession;
  messages: Array<ChatMessage>;
  attachments: Array<Attachment>;
  sources: Array<SearchSource>;
  activities: Array<ToolActivity>;
}

/**
 * Maps typed domain records to SQL. It owns every row mapping and keeps SQL,
 * ResultSet, FileIO, and cleanup retries out of pages and application stores.
 */
export class RelationalChatRepository implements ChatRepositoryPort, AssistantDraftWriter {
  private readonly database: PersistenceGateway;
  private readonly cleanup: AttachmentCleanupWorker;

  constructor(database: PersistenceGateway, cleanup: AttachmentCleanupWorker) {
    this.database = database;
    this.cleanup = cleanup;
  }

  async listSessions(): Promise<Array<ChatSession>> {
    return mapRows(await this.database.query('SELECT * FROM sessions ORDER BY updated_at DESC'), mapSessionRow);
  }

  async getSession(sessionId: string): Promise<ChatSession | undefined> {
    const rows = await this.database.query('SELECT * FROM sessions WHERE id = ?', [sessionId]);
    return rows.length === 0 ? undefined : mapSessionRow(rows[0]);
  }

  async loadSession(sessionId: string): Promise<LoadedChatSession | undefined> {
    const session = await this.getSession(sessionId);
    if (session === undefined) {
      return undefined;
    }
    const messages = await this.listMessages(sessionId);
    const messageIds = await this.database.query('SELECT id FROM messages WHERE session_id = ?', [sessionId]);
    const ids = collectIds(messageIds);
    return {
      session: session,
      messages: messages,
      attachments: await this.listRelated('attachments', ids, mapAttachmentRow),
      sources: await this.listRelated('search_sources', ids, mapSearchSourceRow),
      activities: await this.listRelated('tool_activities', ids, mapToolActivityRow)
    };
  }

  async saveSession(session: ChatSession): Promise<void> {
    await this.database.write(async (): Promise<void> => {
      await this.upsertSession(session);
    });
  }

  async renameSession(sessionId: string, title: string, updatedAt: number): Promise<void> {
    await this.database.write(async (): Promise<void> => {
      await this.database.execute('UPDATE sessions SET title = ?, updated_at = ? WHERE id = ?', [title, updatedAt, sessionId]);
    });
  }

  async deleteSession(sessionId: string): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      // Read the paths after acquiring the serialized transaction. Otherwise a
      // concurrent attachment write could land between the read and delete,
      // leaving a cache file with no durable cleanup record.
      const attachmentPaths = await this.loadAttachmentPathsForSession(sessionId);
      await this.enqueueAttachmentPaths(attachmentPaths, Date.now());
      // Child records must be removed before their messages/session parent.
      await this.database.execute(
        'DELETE FROM tool_activities WHERE message_id IN (SELECT id FROM messages WHERE session_id = ?)',
        [sessionId]
      );
      await this.database.execute(
        'DELETE FROM search_sources WHERE message_id IN (SELECT id FROM messages WHERE session_id = ?)',
        [sessionId]
      );
      await this.database.execute(
        'DELETE FROM attachments WHERE message_id IN (SELECT id FROM messages WHERE session_id = ?)',
        [sessionId]
      );
      await this.database.execute('DELETE FROM messages WHERE session_id = ?', [sessionId]);
      await this.database.execute('DELETE FROM sessions WHERE id = ?', [sessionId]);
    });
    await this.drainCleanupAfterCommit();
  }

  async clearSessions(): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      // As with single-session delete, collect cleanup work atomically with
      // deleting the rows it describes.
      const attachmentPaths = await this.loadAllAttachmentPaths();
      await this.enqueueAttachmentPaths(attachmentPaths, Date.now());
      await this.database.execute('DELETE FROM tool_activities');
      await this.database.execute('DELETE FROM search_sources');
      await this.database.execute('DELETE FROM attachments');
      await this.database.execute('DELETE FROM messages');
      await this.database.execute('DELETE FROM sessions');
      // attachment_cleanup intentionally survives so failed file removals retry durably.
    });
    await this.drainCleanupAfterCommit();
  }

  async listMessages(sessionId: string): Promise<Array<ChatMessage>> {
    return mapRows(
      await this.database.query('SELECT * FROM messages WHERE session_id = ? ORDER BY created_at ASC', [sessionId]),
      mapMessageRow
    );
  }

  async saveMessages(messages: Array<ChatMessage>): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      for (let index = 0; index < messages.length; index += 1) {
        await this.upsertMessage(messages[index]);
      }
    });
  }

  async listAttachments(messageId: string): Promise<Array<Attachment>> {
    return mapRows(
      await this.database.query('SELECT * FROM attachments WHERE message_id = ? ORDER BY created_at ASC', [messageId]),
      mapAttachmentRow
    );
  }

  async listSearchSources(messageIds: Array<string>): Promise<Array<SearchSource>> {
    return await this.listRelated('search_sources', messageIds, mapSearchSourceRow);
  }

  async saveAttachments(attachments: Array<Attachment>): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      for (let index = 0; index < attachments.length; index += 1) {
        await this.upsertAttachment(attachments[index]);
      }
    });
  }

  async saveSearchSources(sources: Array<SearchSource>): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      for (let index = 0; index < sources.length; index += 1) {
        await this.upsertSearchSource(sources[index]);
      }
    });
  }

  async saveToolActivities(activities: Array<ToolActivity>): Promise<void> {
    await this.database.transaction(async (): Promise<void> => {
      for (let index = 0; index < activities.length; index += 1) {
        await this.upsertToolActivity(activities[index]);
      }
    });
  }

  async createStreamingTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    ownerId: string
  ): Promise<void> {
    validateNewStreamingTurn(session, userMessage, assistantPlaceholder, ownerId);
    await this.database.transaction(async (): Promise<void> => {
      if (await this.messageExists(userMessage.id) || await this.messageExists(assistantPlaceholder.id)) {
        throw new PersistenceFailure('invalid_row');
      }
      await this.upsertSessionForTurn(session);
      await this.insertMessage(userMessage, undefined);
      await this.insertMessage(assistantPlaceholder, ownerId);
      for (let index = 0; index < attachments.length; index += 1) {
        if (attachments[index].messageId !== userMessage.id) {
          throw new PersistenceFailure('invalid_row');
        }
        await this.upsertAttachment(attachments[index]);
      }
    });
  }

  async restartAssistantTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    ownerId: string
  ): Promise<boolean> {
    validateRestartStreamingTurn(session, userMessage, assistantPlaceholder, ownerId);
    return await this.database.transaction(async (): Promise<boolean> => {
      if (!(await this.completedUserExists(userMessage)) || !(await this.restartableAssistantExists(assistantPlaceholder))) {
        return false;
      }
      await this.upsertSessionForTurn(session);
      await this.database.execute('DELETE FROM search_sources WHERE message_id = ?', [assistantPlaceholder.id]);
      await this.database.execute('DELETE FROM tool_activities WHERE message_id = ?', [assistantPlaceholder.id]);
      await this.database.execute(
        "UPDATE messages SET text = '', status = 'streaming', model_kind = ?, model_id = ?, reasoning_effort = ?, input_tokens = NULL, output_tokens = NULL, total_tokens = NULL, updated_at = ?, stream_owner = ? " +
        "WHERE id = ? AND role = 'assistant' AND status IN ('failed', 'cancelled', 'interrupted', 'completed')",
        [
          assistantPlaceholder.modelKind === undefined ? null : assistantPlaceholder.modelKind,
          assistantPlaceholder.modelId === undefined ? null : assistantPlaceholder.modelId,
          assistantPlaceholder.reasoningEffort === undefined ? null : assistantPlaceholder.reasoningEffort,
          assistantPlaceholder.updatedAt,
          ownerId,
          assistantPlaceholder.id
        ]
      );
      return true;
    });
  }

  async checkpointAssistantDraft(messageId: string, ownerId: string, text: string, updatedAt: number): Promise<void> {
    // UPDATE only and owner guarded: a deleted assistant or a previous run
    // cannot be recreated or overwrite a manual retry of the same row.
    await this.database.write(async (): Promise<void> => {
      await this.database.execute(
        "UPDATE messages SET text = ?, status = 'streaming', updated_at = ? WHERE id = ? AND role = 'assistant' AND status = 'streaming' AND stream_owner = ?",
        [text, updatedAt, messageId, ownerId]
      );
    });
  }

  async finalizeAssistant(
    message: ChatMessage,
    sources: Array<SearchSource>,
    activities: Array<ToolActivity>,
    ownerId: string
  ): Promise<void> {
    if (message.role !== 'assistant' || message.status === 'streaming' || ownerId.trim().length === 0) {
      throw new PersistenceFailure('invalid_row');
    }
    await this.database.transaction(async (): Promise<void> => {
      if (!(await this.activeAssistantOwnedBy(message.id, ownerId))) {
        return;
      }
      await this.updateFinalAssistant(message, ownerId);
      await this.database.execute('DELETE FROM search_sources WHERE message_id = ?', [message.id]);
      await this.database.execute('DELETE FROM tool_activities WHERE message_id = ?', [message.id]);
      for (let index = 0; index < sources.length; index += 1) {
        if (sources[index].messageId !== message.id) {
          throw new PersistenceFailure('invalid_row');
        }
        await this.upsertSearchSource(sources[index]);
      }
      for (let index = 0; index < activities.length; index += 1) {
        if (activities[index].messageId !== message.id) {
          throw new PersistenceFailure('invalid_row');
        }
        await this.upsertToolActivity(activities[index]);
      }
    });
  }

  async recoverInterruptedStreams(): Promise<number> {
    return this.database.write(async (): Promise<number> => {
      const rows = await this.database.query("SELECT COUNT(*) AS count FROM messages WHERE status = 'streaming'");
      const count = readCount(rows);
      if (count > 0) {
        await this.database.execute("UPDATE messages SET status = 'interrupted', stream_owner = NULL WHERE status = 'streaming'");
      }
      return count;
    });
  }

  /** Startup hook for durable attachment cleanup. It intentionally exposes no filesystem handle. */
  async drainPendingAttachmentCleanup(): Promise<void> {
    await this.cleanup.drain();
  }

  private async upsertSession(session: ChatSession): Promise<void> {
    const row = toSessionRow(session);
    await this.database.execute(
      'INSERT INTO sessions (id, title, model_kind, created_at, updated_at) VALUES (?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET title = excluded.title, model_kind = excluded.model_kind, updated_at = excluded.updated_at',
      rowValues(row, ['id', 'title', 'model_kind', 'created_at', 'updated_at'])
    );
  }

  /** Session records may be touched for a new turn; message rows must never be broadly upserted. */
  private async upsertSessionForTurn(session: ChatSession): Promise<void> {
    await this.upsertSession(session);
  }

  private async insertMessage(message: ChatMessage, ownerId: string | undefined): Promise<void> {
    const row = toMessageRow(message);
    await this.database.execute(
      'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, input_tokens, output_tokens, total_tokens, created_at, updated_at, stream_owner) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      rowValues(row, [
        'id', 'session_id', 'role', 'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'input_tokens',
        'output_tokens', 'total_tokens', 'created_at', 'updated_at'
      ]).concat([ownerId === undefined ? null : ownerId])
    );
  }

  private async upsertMessage(message: ChatMessage): Promise<void> {
    const row = toMessageRow(message);
    await this.database.execute(
      'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, input_tokens, output_tokens, total_tokens, created_at, updated_at) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET session_id = excluded.session_id, role = excluded.role, text = excluded.text, status = excluded.status, ' +
      'model_kind = excluded.model_kind, model_id = excluded.model_id, reasoning_effort = excluded.reasoning_effort, input_tokens = excluded.input_tokens, ' +
      'output_tokens = excluded.output_tokens, total_tokens = excluded.total_tokens, updated_at = excluded.updated_at',
      rowValues(row, [
        'id', 'session_id', 'role', 'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'input_tokens',
        'output_tokens', 'total_tokens', 'created_at', 'updated_at'
      ])
    );
  }

  private async upsertAttachment(attachment: Attachment): Promise<void> {
    const row = toAttachmentRow(attachment);
    await this.database.execute(
      'INSERT INTO attachments (id, message_id, origin, mime_type, normalized_path, thumbnail_path, width, height, byte_size, created_at) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET message_id = excluded.message_id, origin = excluded.origin, mime_type = excluded.mime_type, ' +
      'normalized_path = excluded.normalized_path, thumbnail_path = excluded.thumbnail_path, width = excluded.width, height = excluded.height, byte_size = excluded.byte_size',
      rowValues(row, [
        'id', 'message_id', 'origin', 'mime_type', 'normalized_path', 'thumbnail_path', 'width', 'height', 'byte_size', 'created_at'
      ])
    );
  }

  private async upsertSearchSource(source: SearchSource): Promise<void> {
    const row = toSearchSourceRow(source);
    await this.database.execute(
      'INSERT INTO search_sources (id, message_id, title, url, domain, citation_start, citation_end) VALUES (?, ?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET message_id = excluded.message_id, title = excluded.title, url = excluded.url, domain = excluded.domain, ' +
      'citation_start = excluded.citation_start, citation_end = excluded.citation_end',
      rowValues(row, ['id', 'message_id', 'title', 'url', 'domain', 'citation_start', 'citation_end'])
    );
  }

  private async upsertToolActivity(activity: ToolActivity): Promise<void> {
    const row = toToolActivityRow(activity);
    await this.database.execute(
      'INSERT INTO tool_activities (id, message_id, kind, display_text, status, created_at) VALUES (?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET message_id = excluded.message_id, kind = excluded.kind, display_text = excluded.display_text, status = excluded.status',
      rowValues(row, ['id', 'message_id', 'kind', 'display_text', 'status', 'created_at'])
    );
  }

  private async updateFinalAssistant(message: ChatMessage, ownerId: string): Promise<void> {
    const row = toMessageRow(message);
    await this.database.execute(
      'UPDATE messages SET text = ?, status = ?, model_kind = ?, model_id = ?, reasoning_effort = ?, input_tokens = ?, output_tokens = ?, total_tokens = ?, updated_at = ?, stream_owner = NULL ' +
      "WHERE id = ? AND role = 'assistant' AND status = 'streaming' AND stream_owner = ?",
      rowValues(row, [
        'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'input_tokens', 'output_tokens', 'total_tokens', 'updated_at', 'id'
      ]).concat([ownerId])
    );
  }

  private async completedUserExists(message: ChatMessage): Promise<boolean> {
    const rows = await this.database.query(
      "SELECT id FROM messages WHERE id = ? AND session_id = ? AND role = 'user' AND status = 'completed'",
      [message.id, message.sessionId]
    );
    return rows.length === 1;
  }

  private async restartableAssistantExists(message: ChatMessage): Promise<boolean> {
    const rows = await this.database.query(
      "SELECT id FROM messages WHERE id = ? AND session_id = ? AND role = 'assistant' AND status IN ('failed', 'cancelled', 'interrupted', 'completed')",
      [message.id, message.sessionId]
    );
    return rows.length === 1;
  }

  private async activeAssistantOwnedBy(messageId: string, ownerId: string): Promise<boolean> {
    const rows = await this.database.query(
      "SELECT id FROM messages WHERE id = ? AND role = 'assistant' AND status = 'streaming' AND stream_owner = ?",
      [messageId, ownerId]
    );
    return rows.length === 1;
  }

  private async messageExists(messageId: string): Promise<boolean> {
    const rows = await this.database.query('SELECT id FROM messages WHERE id = ?', [messageId]);
    return rows.length === 1;
  }

  private async listRelated<T>(table: string, messageIds: Array<string>, mapper: (row: PersistenceRow) => T): Promise<Array<T>> {
    if (messageIds.length === 0) {
      return [];
    }
    const placeholders = messageIds.map((): string => '?').join(', ');
    return mapRows(
      await this.database.query(`SELECT * FROM ${table} WHERE message_id IN (${placeholders})`, messageIds),
      mapper
    );
  }

  private async loadAttachmentPathsForSession(sessionId: string): Promise<Array<string>> {
    const rows = await this.database.query(
      'SELECT normalized_path, thumbnail_path FROM attachments WHERE message_id IN (SELECT id FROM messages WHERE session_id = ?)',
      [sessionId]
    );
    return attachmentPathsFromRows(rows);
  }

  private async loadAllAttachmentPaths(): Promise<Array<string>> {
    return attachmentPathsFromRows(await this.database.query('SELECT normalized_path, thumbnail_path FROM attachments'));
  }

  private async enqueueAttachmentPaths(paths: Array<string>, now: number): Promise<void> {
    for (let index = 0; index < paths.length; index += 1) {
      await this.database.execute(
        'INSERT OR IGNORE INTO attachment_cleanup (local_path, attempt_count, next_attempt_at, created_at) VALUES (?, 0, ?, ?)',
        [paths[index], now, now]
      );
    }
  }

  private async drainCleanupAfterCommit(): Promise<void> {
    try {
      await this.cleanup.drain();
    } catch (_) {
      // The transaction is already durable and attachment_cleanup retains retry work.
    }
  }
}

function validateNewStreamingTurn(
  session: ChatSession,
  userMessage: ChatMessage,
  assistantPlaceholder: ChatMessage,
  ownerId: string
): void {
  if (
    ownerId.trim().length === 0 || userMessage.id.trim().length === 0 || assistantPlaceholder.id.trim().length === 0 ||
    userMessage.id === assistantPlaceholder.id || userMessage.role !== 'user' || userMessage.status !== 'completed' ||
    assistantPlaceholder.role !== 'assistant' || assistantPlaceholder.status !== 'streaming' || assistantPlaceholder.text.length !== 0 ||
    userMessage.sessionId !== session.id || assistantPlaceholder.sessionId !== session.id
  ) {
    throw new PersistenceFailure('invalid_row');
  }
}

function validateRestartStreamingTurn(
  session: ChatSession,
  userMessage: ChatMessage,
  assistantPlaceholder: ChatMessage,
  ownerId: string
): void {
  validateNewStreamingTurn(session, userMessage, assistantPlaceholder, ownerId);
}

function rowValues(row: PersistenceRow, names: Array<string>): Array<SqlValue> {
  const values: Array<SqlValue> = [];
  for (let index = 0; index < names.length; index += 1) {
    const value = row.get(names[index]);
    if (value === undefined) {
      throw new PersistenceFailure('invalid_row');
    }
    values.push(value);
  }
  return values;
}

function mapRows<T>(rows: Array<PersistenceRow>, mapper: (row: PersistenceRow) => T): Array<T> {
  const result: Array<T> = [];
  for (let index = 0; index < rows.length; index += 1) {
    result.push(mapper(rows[index]));
  }
  return result;
}

function collectIds(rows: Array<PersistenceRow>): Array<string> {
  const result: Array<string> = [];
  for (let index = 0; index < rows.length; index += 1) {
    const id = rows[index].get('id');
    if (typeof id !== 'string') {
      throw new PersistenceFailure('invalid_row');
    }
    result.push(id);
  }
  return result;
}

function attachmentPathsFromRows(rows: Array<PersistenceRow>): Array<string> {
  const paths: Array<string> = [];
  for (let index = 0; index < rows.length; index += 1) {
    const normalized = rows[index].get('normalized_path');
    const thumbnail = rows[index].get('thumbnail_path');
    if (typeof normalized !== 'string') {
      throw new PersistenceFailure('invalid_row');
    }
    paths.push(validateAttachmentRelativePath(normalized));
    if (typeof thumbnail === 'string') {
      paths.push(validateAttachmentRelativePath(thumbnail));
    }
  }
  return paths;
}

function readCount(rows: Array<PersistenceRow>): number {
  if (rows.length !== 1) {
    throw new PersistenceFailure('invalid_row');
  }
  const value = rows[0].get('count');
  if (typeof value !== 'number') {
    throw new PersistenceFailure('invalid_row');
  }
  return value;
}
