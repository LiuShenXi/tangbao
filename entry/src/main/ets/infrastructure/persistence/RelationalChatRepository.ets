import {
  Attachment,
  ChatMessage,
  ChatSession,
  SearchSource,
  ToolActivity
} from '../../domain/chat/ChatEntities';
import { selectRecentConversationTurns } from '../../domain/chat/ConversationPolicy';
import { ChatRepositoryPort } from '../../domain/ports/ChatPorts';
import {
  RelayEvent,
  RelayEventApplyResult,
  RelayJobBinding,
  RelayJobDescriptor,
  RelayJobState,
  RelaySubmissionCandidate
} from '../../domain/relay/RelayContracts';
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

  async listToolActivities(messageIds: Array<string>): Promise<Array<ToolActivity>> {
    return await this.listRelated('tool_activities', messageIds, mapToolActivityRow);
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

  async createRelayTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    clientTurnId: string,
    profileRevision: number
  ): Promise<void> {
    validateNewStreamingTurn(session, userMessage, assistantPlaceholder, clientTurnId);
    if (!isProfileRevision(profileRevision)) {
      throw new PersistenceFailure('invalid_row');
    }
    await this.database.transaction(async (): Promise<void> => {
      if (await this.messageExists(userMessage.id) || await this.messageExists(assistantPlaceholder.id)) {
        throw new PersistenceFailure('invalid_row');
      }
      await this.upsertSessionForTurn(session);
      await this.insertMessage(userMessage, undefined);
      await this.insertMessage(assistantPlaceholder, clientTurnId);
      for (let index = 0; index < attachments.length; index += 1) {
        if (attachments[index].messageId !== userMessage.id) {
          throw new PersistenceFailure('invalid_row');
        }
        await this.upsertAttachment(attachments[index]);
      }
      await this.database.execute(
        "INSERT INTO relay_jobs (assistant_message_id, user_message_id, client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, upload_ids, acknowledged_at, created_at, updated_at) VALUES (?, ?, ?, NULL, ?, 'submitting', 0, '', NULL, ?, ?)",
        [assistantPlaceholder.id, userMessage.id, clientTurnId, profileRevision, assistantPlaceholder.createdAt, assistantPlaceholder.updatedAt]
      );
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

  async restartRelayAssistantTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    clientTurnId: string,
    profileRevision: number
  ): Promise<boolean> {
    validateRestartStreamingTurn(session, userMessage, assistantPlaceholder, clientTurnId);
    if (!isProfileRevision(profileRevision)) {
      throw new PersistenceFailure('invalid_row');
    }
    return await this.database.transaction(async (): Promise<boolean> => {
      if (!(await this.completedUserExists(userMessage)) || !(await this.restartableAssistantExists(assistantPlaceholder))) {
        return false;
      }
      await this.upsertSessionForTurn(session);
      await this.database.execute('DELETE FROM search_sources WHERE message_id = ?', [assistantPlaceholder.id]);
      await this.database.execute('DELETE FROM tool_activities WHERE message_id = ?', [assistantPlaceholder.id]);
      await this.database.execute(
        "UPDATE messages SET text = '', status = 'streaming', model_kind = ?, model_id = ?, reasoning_effort = ?, reasoning_summary = NULL, input_tokens = NULL, output_tokens = NULL, total_tokens = NULL, updated_at = ?, stream_owner = ? " +
        "WHERE id = ? AND role = 'assistant' AND status IN ('failed', 'cancelled', 'interrupted', 'completed')",
        [
          assistantPlaceholder.modelKind === undefined ? null : assistantPlaceholder.modelKind,
          assistantPlaceholder.modelId === undefined ? null : assistantPlaceholder.modelId,
          assistantPlaceholder.reasoningEffort === undefined ? null : assistantPlaceholder.reasoningEffort,
          assistantPlaceholder.updatedAt,
          clientTurnId,
          assistantPlaceholder.id
        ]
      );
      await this.database.execute('DELETE FROM relay_jobs WHERE assistant_message_id = ?', [assistantPlaceholder.id]);
      await this.database.execute(
        "INSERT INTO relay_jobs (assistant_message_id, user_message_id, client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, upload_ids, acknowledged_at, created_at, updated_at) VALUES (?, ?, ?, NULL, ?, 'submitting', 0, '', NULL, ?, ?)",
        [assistantPlaceholder.id, userMessage.id, clientTurnId, profileRevision, assistantPlaceholder.createdAt, assistantPlaceholder.updatedAt]
      );
      return true;
    });
  }

  async bindRelayJob(assistantMessageId: string, clientTurnId: string, job: RelayJobDescriptor): Promise<RelayJobBinding> {
    if (!isOpaqueId(assistantMessageId) || !isOpaqueId(clientTurnId) || !isOpaqueId(job.id) || !isProfileRevision(job.profileRevision) || !isSequence(job.lastSequence)) {
      throw new PersistenceFailure('invalid_row');
    }
    return await this.database.transaction(async (): Promise<RelayJobBinding> => {
      const rows = await this.database.query(
        "SELECT client_turn_id, last_applied_seq, cancel_requested FROM relay_jobs WHERE assistant_message_id = ? AND state = 'submitting' AND relay_job_id IS NULL",
        [assistantMessageId]
      );
      if (rows.length !== 1 || rows[0].get('client_turn_id') !== clientTurnId) {
        throw new PersistenceFailure('invalid_row');
      }
      const now = Date.now();
      await this.database.execute(
        'UPDATE relay_jobs SET relay_job_id = ?, profile_revision = ?, state = ?, updated_at = ? WHERE assistant_message_id = ? AND client_turn_id = ? AND relay_job_id IS NULL',
        [job.id, job.profileRevision, job.state, now, assistantMessageId, clientTurnId]
      );
      return {
        assistantMessageId: assistantMessageId,
        clientTurnId: clientTurnId,
        relayJobId: job.id,
        profileRevision: job.profileRevision,
        lastAppliedSequence: 0,
        state: job.state,
        cancelRequested: rows[0].get('cancel_requested') === 1
      };
    });
  }

  async setRelayUploadIds(assistantMessageId: string, clientTurnId: string, uploadIds: Array<string>): Promise<void> {
    if (!isOpaqueId(assistantMessageId) || !isOpaqueId(clientTurnId)) {
      throw new PersistenceFailure('invalid_row');
    }
    const serialized = serializeRelayUploadIds(uploadIds);
    await this.database.write(async (): Promise<void> => {
      await this.database.execute(
        "UPDATE relay_jobs SET upload_ids = ?, updated_at = ? WHERE assistant_message_id = ? AND client_turn_id = ? AND state = 'submitting' AND relay_job_id IS NULL",
        [serialized, Date.now(), assistantMessageId, clientTurnId]
      );
    });
  }

  async requestRelayCancellation(assistantMessageId: string, clientTurnId: string, requestedAt: number): Promise<RelayJobBinding> {
    if (!isOpaqueId(assistantMessageId) || !isOpaqueId(clientTurnId) || !Number.isInteger(requestedAt) || requestedAt <= 0) {
      throw new PersistenceFailure('invalid_row');
    }
    return await this.database.transaction(async (): Promise<RelayJobBinding> => {
      const rows = await this.database.query(
        'SELECT assistant_message_id, client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, cancel_requested FROM relay_jobs WHERE assistant_message_id = ?',
        [assistantMessageId]
      );
      if (rows.length !== 1) {
        throw new PersistenceFailure('invalid_row');
      }
      const current = mapRelayJobBindingRow(rows[0]);
      if (current.clientTurnId !== clientTurnId) {
        throw new PersistenceFailure('invalid_row');
      }
      if (current.state === 'completed' || current.state === 'failed' || current.state === 'cancelled') {
        return current;
      }
      if (!current.cancelRequested) {
        await this.database.execute(
          'UPDATE relay_jobs SET cancel_requested = 1, updated_at = ? WHERE assistant_message_id = ? AND client_turn_id = ? AND cancel_requested = 0',
          [requestedAt, assistantMessageId, clientTurnId]
        );
      }
      return {
        assistantMessageId: current.assistantMessageId,
        clientTurnId: current.clientTurnId,
        relayJobId: current.relayJobId,
        profileRevision: current.profileRevision,
        lastAppliedSequence: current.lastAppliedSequence,
        state: current.state,
        cancelRequested: true
      };
    });
  }

  async listRelayJobBindings(): Promise<Array<RelayJobBinding>> {
    const rows = await this.database.query(
      "SELECT assistant_message_id, client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, cancel_requested FROM relay_jobs WHERE (state IN ('submitting', 'queued', 'running') OR (state IN ('completed', 'failed', 'cancelled') AND acknowledged_at IS NULL)) ORDER BY updated_at ASC"
    );
    const result: Array<RelayJobBinding> = [];
    for (let index = 0; index < rows.length; index += 1) {
      result.push(mapRelayJobBindingRow(rows[index]));
    }
    return result;
  }

  async listRelaySubmissionCandidates(): Promise<Array<RelaySubmissionCandidate>> {
    return await this.database.transaction(async (): Promise<Array<RelaySubmissionCandidate>> => {
      const rows = await this.database.query(
        "SELECT assistant_message_id, user_message_id, client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, upload_ids, cancel_requested FROM relay_jobs WHERE state = 'submitting' AND relay_job_id IS NULL AND cancel_requested = 0 ORDER BY updated_at ASC"
      );
      const candidates: Array<RelaySubmissionCandidate> = [];
      for (let index = 0; index < rows.length; index += 1) {
        const binding = mapRelayJobBindingRow(rows[index]);
        const userMessageId = rows[index].get('user_message_id');
        if (typeof userMessageId !== 'string' || !isOpaqueId(userMessageId)) {
          // This row predates the relay-release association and cannot be
          // safely recreated. It is never inferred from local history.
          continue;
        }
        const messageRows = await this.database.query(
          'SELECT * FROM messages WHERE id IN (?, ?)',
          [userMessageId, binding.assistantMessageId]
        );
        if (messageRows.length !== 2) {
          throw new PersistenceFailure('invalid_row');
        }
        let user: ChatMessage | undefined = undefined;
        let assistant: ChatMessage | undefined = undefined;
        for (let messageIndex = 0; messageIndex < messageRows.length; messageIndex += 1) {
          const message = mapMessageRow(messageRows[messageIndex]);
          if (message.id === userMessageId) {
            user = message;
          } else if (message.id === binding.assistantMessageId) {
            assistant = message;
          }
        }
        if (
          user === undefined || assistant === undefined || user.role !== 'user' || user.status !== 'completed' ||
          assistant.role !== 'assistant' || assistant.status !== 'streaming' || user.sessionId !== assistant.sessionId ||
          assistant.modelKind === undefined
        ) {
          throw new PersistenceFailure('invalid_row');
        }
        const sessionRows = await this.database.query('SELECT * FROM sessions WHERE id = ?', [user.sessionId]);
        if (sessionRows.length !== 1) {
          throw new PersistenceFailure('invalid_row');
        }
        const allMessages = await this.listMessages(user.sessionId);
        const priorMessages: Array<ChatMessage> = [];
        for (let messageIndex = 0; messageIndex < allMessages.length; messageIndex += 1) {
          const message = allMessages[messageIndex];
          if (message.id !== user.id && message.id !== assistant.id) {
            priorMessages.push(message);
          }
        }
        candidates.push({
          binding: binding,
          session: mapSessionRow(sessionRows[0]),
          user: user,
          assistant: assistant,
          history: selectRecentConversationTurns(priorMessages),
          attachments: await this.listAttachments(user.id),
          uploadIds: parseRelayUploadIds(rows[index].get('upload_ids')),
          profileKind: assistant.modelKind
        });
      }
      return candidates;
    });
  }

  async applyRelayEvent(binding: RelayJobBinding, event: RelayEvent, updatedAt: number): Promise<RelayEventApplyResult> {
    if (!isOpaqueId(binding.assistantMessageId) || binding.relayJobId === undefined || !isOpaqueId(binding.relayJobId) || !isSequence(event.seq)) {
      throw new PersistenceFailure('invalid_row');
    }
    return await this.database.transaction(async (): Promise<RelayEventApplyResult> => {
      const rows = await this.database.query(
        'SELECT client_turn_id, relay_job_id, profile_revision, state, last_applied_seq, cancel_requested FROM relay_jobs WHERE assistant_message_id = ?',
        [binding.assistantMessageId]
      );
      if (rows.length !== 1) {
        throw new PersistenceFailure('invalid_row');
      }
      const current = mapRelayJobBindingRowWithAssistant(rows[0], binding.assistantMessageId);
      if (current.relayJobId !== binding.relayJobId || current.clientTurnId !== binding.clientTurnId) {
        throw new PersistenceFailure('invalid_row');
      }
      if (event.seq <= current.lastAppliedSequence) {
        return { outcome: 'duplicate', binding: current, terminal: isTerminalEvent(event) };
      }
      if (event.seq !== current.lastAppliedSequence + 1) {
        return { outcome: 'gap', binding: current, terminal: false };
      }

      let nextState: RelayJobState = current.state === 'submitting' ? 'queued' : current.state as RelayJobState;
      if (event.type === 'text_delta' && event.textDelta !== undefined) {
        await this.database.execute(
          "UPDATE messages SET text = text || ?, updated_at = ? WHERE id = ? AND role = 'assistant' AND status = 'streaming'",
          [event.textDelta, updatedAt, binding.assistantMessageId]
        );
      }
      if (event.type === 'reasoning_summary_delta' && event.reasoningSummaryDelta !== undefined) {
        await this.database.execute(
          "UPDATE messages SET reasoning_summary = substr(COALESCE(reasoning_summary, '') || ?, 1, 4096), updated_at = ? WHERE id = ? AND role = 'assistant' AND status = 'streaming'",
          [event.reasoningSummaryDelta, updatedAt, binding.assistantMessageId]
        );
      }
      if (event.type === 'sources' && event.sources !== undefined) {
        await this.database.execute('DELETE FROM search_sources WHERE message_id = ?', [binding.assistantMessageId]);
        for (let index = 0; index < event.sources.length; index += 1) {
          const source = event.sources[index];
          await this.upsertSearchSource({
            id: source.id,
            messageId: binding.assistantMessageId,
            title: source.title,
            url: source.url,
            domain: source.domain,
            citationStart: source.citationStart,
            citationEnd: source.citationEnd
          });
        }
      }
      if (event.type === 'tool_activity' && event.activity !== undefined) {
        await this.upsertToolActivity({
          id: event.activity.id,
          messageId: binding.assistantMessageId,
          kind: event.activity.kind,
          displayText: event.activity.displayText,
          status: event.activity.status,
          createdAt: event.activity.createdAt
        });
      }
      if (event.type === 'terminal') {
        nextState = event.terminalStatus === undefined ? 'failed' : event.terminalStatus;
        await this.database.execute(
          'UPDATE messages SET status = ?, input_tokens = ?, output_tokens = ?, total_tokens = ?, updated_at = ?, stream_owner = NULL WHERE id = ? AND role = \'assistant\' AND status = \'streaming\'',
          [
            nextState,
            event.usage === undefined ? null : event.usage.inputTokens,
            event.usage === undefined ? null : event.usage.outputTokens,
            event.usage === undefined ? null : event.usage.totalTokens,
            updatedAt,
            binding.assistantMessageId
          ]
        );
      }
      await this.database.execute(
        'UPDATE relay_jobs SET last_applied_seq = ?, state = ?, updated_at = ? WHERE assistant_message_id = ? AND last_applied_seq = ?',
        [event.seq, nextState, updatedAt, binding.assistantMessageId, current.lastAppliedSequence]
      );
      const next: RelayJobBinding = {
        assistantMessageId: current.assistantMessageId,
        clientTurnId: current.clientTurnId,
        relayJobId: current.relayJobId,
        profileRevision: current.profileRevision,
        lastAppliedSequence: event.seq,
        state: nextState,
        cancelRequested: current.cancelRequested
      };
      return { outcome: 'applied', binding: next, terminal: isTerminalEvent(event) };
    });
  }

  async markRelayJobAcknowledged(binding: RelayJobBinding, acknowledgedAt: number): Promise<void> {
    if (
      !isOpaqueId(binding.assistantMessageId) || !isOpaqueId(binding.clientTurnId) || binding.relayJobId === undefined ||
      !isOpaqueId(binding.relayJobId) || !isSequence(binding.lastAppliedSequence) ||
      (binding.state !== 'completed' && binding.state !== 'failed' && binding.state !== 'cancelled') ||
      !Number.isInteger(acknowledgedAt) || acknowledgedAt <= 0
    ) {
      throw new PersistenceFailure('invalid_row');
    }
    await this.database.transaction(async (): Promise<void> => {
      const rows = await this.database.query(
        'SELECT client_turn_id, relay_job_id, state, last_applied_seq, acknowledged_at, cancel_requested FROM relay_jobs WHERE assistant_message_id = ?',
        [binding.assistantMessageId]
      );
      if (rows.length !== 1 || rows[0].get('client_turn_id') !== binding.clientTurnId || rows[0].get('relay_job_id') !== binding.relayJobId ||
        rows[0].get('state') !== binding.state || rows[0].get('last_applied_seq') !== binding.lastAppliedSequence) {
        throw new PersistenceFailure('invalid_row');
      }
      if (rows[0].get('acknowledged_at') !== null) {
        return;
      }
      await this.database.execute(
        'UPDATE relay_jobs SET acknowledged_at = ?, updated_at = ? WHERE assistant_message_id = ? AND acknowledged_at IS NULL',
        [acknowledgedAt, acknowledgedAt, binding.assistantMessageId]
      );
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
      // Legacy, unbound rows may still be made locally terminal after a
      // storage-recovery failure. Relay-owned rows retain their job/cursor and
      // must instead be replayed on the next authenticated lifecycle event.
      const rows = await this.database.query(
        "SELECT COUNT(*) AS count FROM messages WHERE status = 'streaming' AND id NOT IN (SELECT assistant_message_id FROM relay_jobs WHERE state IN ('submitting', 'queued', 'running'))"
      );
      const count = readCount(rows);
      if (count > 0) {
        await this.database.execute(
          "UPDATE messages SET status = 'interrupted', stream_owner = NULL WHERE status = 'streaming' AND id NOT IN (SELECT assistant_message_id FROM relay_jobs WHERE state IN ('submitting', 'queued', 'running'))"
        );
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
      'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, reasoning_summary, input_tokens, output_tokens, total_tokens, created_at, updated_at, stream_owner) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      rowValues(row, [
        'id', 'session_id', 'role', 'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'reasoning_summary', 'input_tokens',
        'output_tokens', 'total_tokens', 'created_at', 'updated_at'
      ]).concat([ownerId === undefined ? null : ownerId])
    );
  }

  private async upsertMessage(message: ChatMessage): Promise<void> {
    const row = toMessageRow(message);
    await this.database.execute(
      'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, reasoning_summary, input_tokens, output_tokens, total_tokens, created_at, updated_at) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ' +
      'ON CONFLICT(id) DO UPDATE SET session_id = excluded.session_id, role = excluded.role, text = excluded.text, status = excluded.status, ' +
      'model_kind = excluded.model_kind, model_id = excluded.model_id, reasoning_effort = excluded.reasoning_effort, reasoning_summary = excluded.reasoning_summary, input_tokens = excluded.input_tokens, ' +
      'output_tokens = excluded.output_tokens, total_tokens = excluded.total_tokens, updated_at = excluded.updated_at',
      rowValues(row, [
        'id', 'session_id', 'role', 'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'reasoning_summary', 'input_tokens',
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
      'UPDATE messages SET text = ?, status = ?, model_kind = ?, model_id = ?, reasoning_effort = ?, reasoning_summary = ?, input_tokens = ?, output_tokens = ?, total_tokens = ?, updated_at = ?, stream_owner = NULL ' +
      "WHERE id = ? AND role = 'assistant' AND status = 'streaming' AND stream_owner = ?",
      rowValues(row, [
        'text', 'status', 'model_kind', 'model_id', 'reasoning_effort', 'reasoning_summary', 'input_tokens', 'output_tokens', 'total_tokens', 'updated_at', 'id'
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

function mapRelayJobBindingRow(row: PersistenceRow): RelayJobBinding {
  const assistantMessageId = row.get('assistant_message_id');
  if (typeof assistantMessageId !== 'string') {
    throw new PersistenceFailure('invalid_row');
  }
  return mapRelayJobBindingRowWithAssistant(row, assistantMessageId);
}

function mapRelayJobBindingRowWithAssistant(row: PersistenceRow, assistantMessageId: string): RelayJobBinding {
  const clientTurnId = row.get('client_turn_id');
  const relayJobId = row.get('relay_job_id');
  const profileRevision = row.get('profile_revision');
  const state = row.get('state');
  const lastAppliedSequence = row.get('last_applied_seq');
  const cancelRequested = row.get('cancel_requested');
  if (
    clientTurnId === undefined || relayJobId === undefined || profileRevision === undefined || state === undefined || lastAppliedSequence === undefined ||
    !isOpaqueId(assistantMessageId) || typeof clientTurnId !== 'string' || !isOpaqueId(clientTurnId) ||
    (relayJobId !== null && (typeof relayJobId !== 'string' || !isOpaqueId(relayJobId))) ||
    !isProfileRevision(profileRevision) || !isRelayBindingState(state) || !isSequence(lastAppliedSequence) ||
    (cancelRequested !== 0 && cancelRequested !== 1)
  ) {
    throw new PersistenceFailure('invalid_row');
  }
  return {
    assistantMessageId: assistantMessageId,
    clientTurnId: clientTurnId as string,
    relayJobId: relayJobId === null ? undefined : relayJobId as string,
    profileRevision: profileRevision as number,
    lastAppliedSequence: lastAppliedSequence as number,
    state: state as RelayJobState | 'submitting',
    cancelRequested: cancelRequested === 1
  };
}

function isOpaqueId(value: string): boolean {
  return /^[A-Za-z0-9._-]{1,160}$/.test(value);
}

function serializeRelayUploadIds(uploadIds: Array<string>): string {
  if (uploadIds.length > 4) {
    throw new PersistenceFailure('invalid_row');
  }
  for (let index = 0; index < uploadIds.length; index += 1) {
    if (!isOpaqueId(uploadIds[index])) {
      throw new PersistenceFailure('invalid_row');
    }
  }
  return uploadIds.join(',');
}

function parseRelayUploadIds(value: SqlValue | undefined): Array<string> {
  if (typeof value !== 'string') {
    throw new PersistenceFailure('invalid_row');
  }
  if (value.length === 0) {
    return [];
  }
  const uploadIds = value.split(',');
  if (uploadIds.length > 4) {
    throw new PersistenceFailure('invalid_row');
  }
  for (let index = 0; index < uploadIds.length; index += 1) {
    if (!isOpaqueId(uploadIds[index])) {
      throw new PersistenceFailure('invalid_row');
    }
  }
  return uploadIds;
}

function isProfileRevision(value: SqlValue): boolean {
  return typeof value === 'number' && Number.isInteger(value) && value > 0 && value < Number.MAX_SAFE_INTEGER;
}

function isSequence(value: SqlValue): boolean {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0 && value < Number.MAX_SAFE_INTEGER;
}

function isRelayBindingState(value: SqlValue): boolean {
  return value === 'submitting' || value === 'queued' || value === 'running' || value === 'completed' || value === 'failed' || value === 'cancelled';
}

function isTerminalEvent(event: RelayEvent): boolean {
  return event.type === 'terminal';
}
