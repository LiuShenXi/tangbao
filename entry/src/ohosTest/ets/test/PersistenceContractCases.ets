import { AttachmentCleanupWorker } from '../../../main/ets/infrastructure/persistence/AttachmentCleanupWorker';
import {
  AttachmentFileGateway,
  mapAttachmentRow,
  mapMessageRow,
  mapSessionRow,
  PersistenceGateway,
  PersistenceRow,
  SCHEMA_V1_SQL,
  SCHEMA_V2_SQL,
  SCHEMA_V3_SQL,
  SCHEMA_V4_SQL,
  SCHEMA_V5_SQL,
  SCHEMA_V6_SQL,
  SCHEMA_V7_SQL,
  TANGBAO_SCHEMA_VERSION,
  SqlValue,
  toAttachmentRow,
  validateAttachmentRelativePath
} from '../../../main/ets/infrastructure/persistence/PersistenceContracts';
import { migrateTangbaoSchema } from '../../../main/ets/infrastructure/persistence/PersistenceSchema';
import { RelationalChatRepository } from '../../../main/ets/infrastructure/persistence/RelationalChatRepository';
import {
  AssistantDraftWriter,
  DraftCheckpointController,
  DraftCheckpointScheduler,
  ScheduledDraftTask
} from '../../../main/ets/infrastructure/persistence/DraftCheckpointController';
import { ChatMessage, SearchSource } from '../../../main/ets/domain/chat/ChatEntities';

class FakePersistenceGateway implements PersistenceGateway {
  readonly executed: Array<string> = [];
  readonly transactionEvents: Array<string> = [];
  schemaVersion = 0;
  private readonly partialColumns: Map<string, Set<string>> = new Map<string, Set<string>>();
  attachmentRows: Array<PersistenceRow> = [];
  cleanupRows: Array<PersistenceRow> = [];
  finalMessageExists = true;
  streamingCount = 0;
  failNextExecute = false;

  seedColumn(table: string, column: string): void {
    let columns = this.partialColumns.get(table);
    if (columns === undefined) {
      columns = new Set<string>();
      this.partialColumns.set(table, columns);
    }
    columns.add(column);
  }

  async execute(sql: string, _args?: Array<SqlValue>): Promise<void> {
    this.executed.push(sql);
    if (this.failNextExecute) {
      this.failNextExecute = false;
      throw new Error('fixture-only database failure');
    }
    if (sql === SCHEMA_V2_SQL[0]) {
      this.seedColumn('messages', 'stream_owner');
    }
    if (sql === SCHEMA_V3_SQL[0]) {
      this.seedColumn('attachments', 'thumbnail_path');
    }
    if (sql === SCHEMA_V3_SQL[1]) {
      this.seedColumn('attachments', 'width');
    }
    if (sql === SCHEMA_V3_SQL[2]) {
      this.seedColumn('attachments', 'height');
    }
    if (sql === SCHEMA_V3_SQL[3]) {
      this.seedColumn('attachments', 'byte_size');
    }
    if (sql === SCHEMA_V4_SQL[0]) {
      this.seedColumn('messages', 'reasoning_summary');
    }
    if (sql === SCHEMA_V5_SQL[0]) {
      this.seedColumn('relay_jobs', 'user_message_id');
    }
    if (sql === SCHEMA_V5_SQL[1]) {
      this.seedColumn('relay_jobs', 'upload_ids');
    }
    if (sql === SCHEMA_V5_SQL[2]) {
      this.seedColumn('relay_jobs', 'acknowledged_at');
    }
    if (sql === SCHEMA_V7_SQL[0]) {
      this.seedColumn('relay_jobs', 'cancel_requested');
    }
  }

  async query(sql: string, _args?: Array<SqlValue>): Promise<Array<PersistenceRow>> {
    if (sql === 'PRAGMA user_version') {
      const row = new Map<string, SqlValue>();
      row.set('user_version', this.schemaVersion);
      return [row];
    }
    if (sql === 'PRAGMA table_info(messages)' || sql === 'PRAGMA table_info(attachments)' || sql === 'PRAGMA table_info(relay_jobs)') {
      const table = sql === 'PRAGMA table_info(messages)' ? 'messages' : (sql === 'PRAGMA table_info(attachments)' ? 'attachments' : 'relay_jobs');
      const result: Array<PersistenceRow> = [];
      const candidates = table === 'messages'
        ? ['stream_owner', 'reasoning_summary']
        : (table === 'attachments' ? ['thumbnail_path', 'width', 'height', 'byte_size'] : ['user_message_id', 'upload_ids', 'acknowledged_at', 'cancel_requested']);
      for (let index = 0; index < candidates.length; index += 1) {
        if (this.hasColumn(table, candidates[index])) {
          const row = new Map<string, SqlValue>();
          row.set('name', candidates[index]);
          result.push(row);
        }
      }
      return result;
    }
    if (sql.indexOf('SELECT normalized_path, thumbnail_path FROM attachments') === 0) {
      return this.attachmentRows;
    }
    if (sql.indexOf('SELECT local_path, attempt_count FROM attachment_cleanup') === 0) {
      return this.cleanupRows;
    }
    if (sql.indexOf("SELECT COUNT(*) AS count FROM messages WHERE status = 'streaming'") === 0) {
      const row = new Map<string, SqlValue>();
      row.set('count', this.streamingCount);
      return [row];
    }
    if (sql.indexOf('SELECT id FROM messages WHERE id = ?') === 0) {
      if (!this.finalMessageExists) {
        return [];
      }
      const row = new Map<string, SqlValue>();
      row.set('id', 'assistant-1');
      return [row];
    }
    return [];
  }

  private hasColumn(table: string, column: string): boolean {
    if (this.partialColumns.get(table)?.has(column) === true) {
      return true;
    }
    if (table === 'messages') {
      return (column === 'stream_owner' && this.schemaVersion >= 2) || (column === 'reasoning_summary' && this.schemaVersion >= 4);
    }
    if (table === 'attachments') {
      return this.schemaVersion >= 3;
    }
    if (column === 'cancel_requested') {
      return this.schemaVersion >= 7;
    }
    return this.schemaVersion >= 5;
  }

  async write<T>(operation: () => Promise<T>): Promise<T> {
    this.transactionEvents.push('write');
    return operation();
  }

  async transaction<T>(operation: () => Promise<T>): Promise<T> {
    this.transactionEvents.push('begin');
    try {
      const result = await operation();
      this.transactionEvents.push('commit');
      return result;
    } catch (_) {
      this.transactionEvents.push('rollback');
      throw new Error('fixture transaction rollback');
    }
  }
}

class FakeAttachmentFiles implements AttachmentFileGateway {
  readonly removed: Array<string> = [];
  fail = false;

  async remove(relativePath: string): Promise<void> {
    this.removed.push(relativePath);
    if (this.fail) {
      throw new Error('fixture-only file failure');
    }
  }
}

class FakeScheduler implements DraftCheckpointScheduler {
  private readonly tasks: Array<FakeScheduledTask> = [];
  readonly delays: Array<number> = [];

  schedule(delayMs: number, task: () => void): ScheduledDraftTask {
    this.delays.push(delayMs);
    const item = new FakeScheduledTask(task);
    this.tasks.push(item);
    return item;
  }

  runAll(): void {
    for (let index = 0; index < this.tasks.length; index += 1) {
      this.tasks[index].run();
    }
  }
}

class FakeScheduledTask implements ScheduledDraftTask {
  private readonly task: () => void;
  private cancelled = false;
  private ran = false;

  constructor(task: () => void) {
    this.task = task;
  }

  cancel(): void {
    this.cancelled = true;
  }

  run(): void {
    if (!this.cancelled && !this.ran) {
      this.ran = true;
      this.task();
    }
  }
}

class FakeDraftWriter implements AssistantDraftWriter {
  readonly writes: Array<string> = [];

  async checkpointAssistantDraft(messageId: string, _ownerId: string, text: string, updatedAt: number): Promise<void> {
    this.writes.push(messageId + ':' + text + ':' + updatedAt);
  }
}

export async function verifySchemaMigrationIsVersionedAndIdempotent(): Promise<void> {
  const database = new FakePersistenceGateway();
  await migrateTangbaoSchema(database);
  assertCondition(database.transactionEvents[0] === 'begin' && database.transactionEvents[1] === 'commit', 'v0 migration must be transactional.');
  assertCondition(
    database.executed.length === SCHEMA_V1_SQL.length + SCHEMA_V2_SQL.length + SCHEMA_V3_SQL.length + SCHEMA_V4_SQL.length + SCHEMA_V5_SQL.length + SCHEMA_V6_SQL.length + SCHEMA_V7_SQL.length + 1,
    'v0 migration must create v1 objects, then apply v2-v7 migrations.'
  );
  assertCondition(database.executed.some((sql: string): boolean => sql.indexOf('attachment_cleanup') >= 0), 'Schema must include durable attachment cleanup.');
  assertCondition(!database.executed.some((sql: string): boolean => sql.toLowerCase().indexOf('api_key') >= 0), 'Schema must never declare a credential column.');

  const versionOne = new FakePersistenceGateway();
  versionOne.schemaVersion = 1;
  await migrateTangbaoSchema(versionOne);
  assertCondition(
    versionOne.executed.length === SCHEMA_V2_SQL.length + SCHEMA_V3_SQL.length + SCHEMA_V4_SQL.length + SCHEMA_V5_SQL.length + SCHEMA_V6_SQL.length + SCHEMA_V7_SQL.length + 1 && versionOne.transactionEvents[0] === 'begin' && versionOne.transactionEvents[1] === 'commit',
    'v1 open must apply the later schema migrations transactionally.'
  );

  const versionTwo = new FakePersistenceGateway();
  versionTwo.schemaVersion = 2;
  await migrateTangbaoSchema(versionTwo);
  assertCondition(
    versionTwo.executed.length === SCHEMA_V3_SQL.length + SCHEMA_V4_SQL.length + SCHEMA_V5_SQL.length + SCHEMA_V6_SQL.length + SCHEMA_V7_SQL.length + 1 && versionTwo.transactionEvents[0] === 'begin' && versionTwo.transactionEvents[1] === 'commit',
    'v2 open must add attachment/relay metadata and widen the model-kind constraint.'
  );

  const versionFour = new FakePersistenceGateway();
  versionFour.schemaVersion = 4;
  await migrateTangbaoSchema(versionFour);
  assertCondition(
    versionFour.executed.length === (SCHEMA_V4_SQL.length - 1) + SCHEMA_V5_SQL.length + SCHEMA_V6_SQL.length + SCHEMA_V7_SQL.length + 1,
    'v4 open must add durable relay metadata and widen the model-kind constraint.'
  );

  const versionFive = new FakePersistenceGateway();
  versionFive.schemaVersion = 5;
  await migrateTangbaoSchema(versionFive);
  assertCondition(
    versionFive.executed.length === (SCHEMA_V4_SQL.length - 1) + (SCHEMA_V5_SQL.length - 3) + SCHEMA_V6_SQL.length + SCHEMA_V7_SQL.length + 1 &&
      versionFive.executed.indexOf(SCHEMA_V6_SQL[4]) < versionFive.executed.indexOf(SCHEMA_V6_SQL[6]) &&
      versionFive.executed.indexOf(SCHEMA_V6_SQL[5]) < versionFive.executed.indexOf(SCHEMA_V6_SQL[7]),
    'v5 must copy session/message rows before removing the legacy constraint tables.'
  );
}

export async function verifySchemaRollbackLeavesNoCommit(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.failNextExecute = true;
  try {
    await migrateTangbaoSchema(database);
  } catch (_) {
    assertCondition(database.transactionEvents.indexOf('rollback') >= 0, 'Failed migration must roll back.');
    assertCondition(database.transactionEvents.indexOf('commit') < 0, 'Failed migration must not commit.');
    return;
  }
  throw new Error('Migration failure should have been observable.');
}

export async function verifySchemaRepairsVersionZeroPartialColumnMigration(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.seedColumn('messages', 'stream_owner');
  database.seedColumn('attachments', 'thumbnail_path');
  database.seedColumn('attachments', 'width');
  await migrateTangbaoSchema(database);
  assertCondition(
    database.executed.indexOf(SCHEMA_V2_SQL[0]) < 0 && database.executed.indexOf(SCHEMA_V3_SQL[0]) < 0 &&
      database.executed.indexOf(SCHEMA_V3_SQL[1]) < 0 && database.executed.indexOf(SCHEMA_V3_SQL[2]) >= 0 &&
      database.executed.indexOf(SCHEMA_V3_SQL[3]) >= 0,
    'A user_version zero database with pre-existing v2/v3 columns must add only the missing columns.'
  );
  assertCondition(
    database.transactionEvents.indexOf('commit') >= 0 && database.executed.indexOf('PRAGMA user_version = ' + TANGBAO_SCHEMA_VERSION.toString()) >= 0,
    'A repaired partial migration must commit and advance its schema version only after all missing columns exist.'
  );
}

export function verifyTypedRowsRoundTripAndRejectMalformedRows(): void {
  const session = mapSessionRow(sessionRow());
  const message = mapMessageRow(completedMessageRow());
  const attachment = mapAttachmentRow(attachmentRow());
  const attachmentRowValues = toAttachmentRow(attachment);
  assertCondition(session.modelKind === 'terra' && message.modelId === 'gpt-5.6-terra', 'Rows must preserve historical model metadata.');
  assertCondition(message.inputTokens === 2 && attachment.normalizedPath === 'attachments/session-a/attachment-1.jpg', 'Rows must preserve typed nullable usage and attachment metadata.');
  assertCondition(
    attachment.thumbnailPath === 'attachments/session-a/attachment-1-thumb.jpg' && attachment.width === 4 && attachment.byteSize === 6 &&
    !attachmentRowValues.has('uri') && !attachmentRowValues.has('base64'),
    'v3 attachment round-trips must retain only controlled file paths and metadata.'
  );
  expectThrow((): void => {
    mapMessageRow(invalidStatusRow());
  }, 'Unknown persisted statuses must be rejected.');
}

export function verifyAttachmentPathPolicyRejectsEscapesAndUris(): void {
  assertCondition(validateAttachmentRelativePath('attachments/session-a/a.jpg') === 'attachments/session-a/a.jpg', 'A sandbox-relative attachment path must be session-contained.');
  const invalid = ['/tmp/a.jpg', 'C:/tmp/a.jpg', '../a.jpg', 'attachments/a.jpg', 'attachments/../a.jpg', 'file:///a.jpg', 'data:image/png;base64,x', 'attachments\\a.jpg'];
  for (let index = 0; index < invalid.length; index += 1) {
    expectThrow((): void => {
      validateAttachmentRelativePath(invalid[index]);
    }, 'Unsafe attachment paths must be rejected.');
  }
}

export async function verifyDeleteQueuesCleanupBeforeChildFirstDelete(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.attachmentRows = [attachmentPathRow()];
  const files = new FakeAttachmentFiles();
  const cleanup = new AttachmentCleanupWorker(database, files);
  const repository = new RelationalChatRepository(database, cleanup);
  await repository.deleteSession('session-1');
  const queueIndex = indexOfSql(database.executed, 'INSERT OR IGNORE INTO attachment_cleanup');
  const toolIndex = indexOfSql(database.executed, 'DELETE FROM tool_activities');
  const sourceIndex = indexOfSql(database.executed, 'DELETE FROM search_sources');
  const attachmentIndex = indexOfSql(database.executed, 'DELETE FROM attachments');
  const messageIndex = indexOfSql(database.executed, 'DELETE FROM messages');
  const sessionIndex = indexOfSql(database.executed, 'DELETE FROM sessions');
  assertCondition(queueIndex >= 0 && queueIndex < toolIndex, 'Attachment paths must be queued in the delete transaction first.');
  assertCondition(toolIndex < sourceIndex && sourceIndex < attachmentIndex && attachmentIndex < messageIndex && messageIndex < sessionIndex, 'Delete must proceed child first.');
  assertCondition(files.removed.length === 0, 'No filesystem deletion may occur until after transaction commit; the fake due queue is empty.');
}

export async function verifyCleanupFailureRemainsDurableForRetry(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.cleanupRows = [cleanupRow()];
  const files = new FakeAttachmentFiles();
  files.fail = true;
  const cleanup = new AttachmentCleanupWorker(database, files);
  await cleanup.drain(1000);
  assertCondition(indexOfSql(database.executed, 'UPDATE attachment_cleanup SET attempt_count') >= 0, 'Failed file deletion must update a durable retry record.');
}

export async function verifyCleanupRemovesFullAndThumbnailFiles(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.cleanupRows = [cleanupRow(), thumbnailCleanupRow()];
  const files = new FakeAttachmentFiles();
  await new AttachmentCleanupWorker(database, files).drain(1000);
  assertCondition(
    files.removed.length === 2 && files.removed.indexOf('attachments/session-a/a.jpg') >= 0 && files.removed.indexOf('attachments/session-a/a-thumb.jpg') >= 0,
    'Session cleanup must remove both normalized and thumbnail cache files.'
  );
}

export async function verifyFinalizationAndRecoveryCannotResurrectStreamingRows(): Promise<void> {
  const database = new FakePersistenceGateway();
  database.finalMessageExists = false;
  database.streamingCount = 2;
  const repository = new RelationalChatRepository(database, new AttachmentCleanupWorker(database, new FakeAttachmentFiles()));
  await repository.finalizeAssistant(assistantMessage('completed'), [searchSource()], [], 'owner-1');
  assertCondition(indexOfSql(database.executed, 'INSERT INTO search_sources') < 0, 'Finalization after a deleted message must not create orphan source rows.');
  const recovered = await repository.recoverInterruptedStreams();
  assertCondition(recovered === 2 && indexOfSql(database.executed, "UPDATE messages SET status = 'interrupted'") >= 0, 'Startup must convert streaming placeholders to interrupted.');
  await repository.checkpointAssistantDraft('assistant-1', 'owner-1', 'late text', 4);
  assertCondition(indexOfSql(database.executed, 'UPDATE messages SET text') >= 0 && indexOfSql(database.executed, 'INSERT INTO messages') < 0, 'Late checkpoints must be UPDATE-only.');
}

export async function verifyDraftCheckpointCoalescesFlushesAndCancels(): Promise<void> {
  const scheduler = new FakeScheduler();
  const writer = new FakeDraftWriter();
  const checkpoints = new DraftCheckpointController(writer, scheduler);
  checkpoints.update('assistant-1', 'owner-1', 'first', 1);
  checkpoints.update('assistant-1', 'owner-1', 'latest', 2);
  assertCondition(scheduler.delays.length === 1 && scheduler.delays[0] === 750, 'Draft checkpoints must use the 750 ms persistence interval.');
  scheduler.runAll();
  await flushMicrotasks();
  assertCondition(writer.writes.length === 1 && writer.writes[0] === 'assistant-1:latest:2', 'The 750 ms checkpoint must keep only the latest snapshot.');

  checkpoints.update('assistant-2', 'owner-2', 'draft', 3);
  checkpoints.cancel('assistant-2');
  scheduler.runAll();
  await flushMicrotasks();
  assertCondition(writer.writes.length === 1, 'Cancelled drafts must not write after cancellation.');

  checkpoints.update('assistant-3', 'owner-3', 'draft', 4);
  await checkpoints.flush('assistant-3', 'owner-3', 'final', 5);
  assertCondition(writer.writes[1] === 'assistant-3:final:5', 'Final flush must persist the supplied latest snapshot immediately.');
}

function assistantMessage(status: 'completed' | 'failed' | 'cancelled' | 'interrupted'): ChatMessage {
  return {
    id: 'assistant-1', sessionId: 'session-1', role: 'assistant', text: 'final', status: status,
    modelKind: 'terra', modelId: 'gpt-5.6-terra', reasoningEffort: 'medium', inputTokens: 1, outputTokens: 2,
    totalTokens: 3, createdAt: 1, updatedAt: 2
  };
}

function searchSource(): SearchSource {
  return {
    id: 'source',
    messageId: 'assistant-1',
    title: 'T',
    url: 'https://example.com',
    domain: 'example.com'
  };
}

function sessionRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', 'session-1');
  row.set('title', 'Title');
  row.set('model_kind', 'terra');
  row.set('created_at', 1);
  row.set('updated_at', 2);
  return row;
}

function completedMessageRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', 'assistant-1');
  row.set('session_id', 'session-1');
  row.set('role', 'assistant');
  row.set('text', 'done');
  row.set('status', 'completed');
  row.set('model_kind', 'terra');
  row.set('model_id', 'gpt-5.6-terra');
  row.set('reasoning_effort', 'high');
  row.set('input_tokens', 2);
  row.set('output_tokens', 3);
  row.set('total_tokens', 5);
  row.set('created_at', 3);
  row.set('updated_at', 4);
  return row;
}

function invalidStatusRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', 'bad');
  row.set('session_id', 's');
  row.set('role', 'assistant');
  row.set('text', 'x');
  row.set('status', 'unknown');
  row.set('model_kind', null);
  row.set('model_id', null);
  row.set('reasoning_effort', null);
  row.set('input_tokens', null);
  row.set('output_tokens', null);
  row.set('total_tokens', null);
  row.set('created_at', 1);
  row.set('updated_at', 1);
  return row;
}

function attachmentRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('id', 'attachment-1');
  row.set('message_id', 'assistant-1');
  row.set('origin', 'photo');
  row.set('mime_type', 'image/jpeg');
  row.set('normalized_path', 'attachments/session-a/attachment-1.jpg');
  row.set('thumbnail_path', 'attachments/session-a/attachment-1-thumb.jpg');
  row.set('width', 4);
  row.set('height', 5);
  row.set('byte_size', 6);
  row.set('created_at', 7);
  return row;
}

function attachmentPathRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('normalized_path', 'attachments/session-a/a.jpg');
  row.set('thumbnail_path', 'attachments/session-a/a-thumb.jpg');
  return row;
}

function cleanupRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('local_path', 'attachments/session-a/a.jpg');
  row.set('attempt_count', 0);
  return row;
}

function thumbnailCleanupRow(): PersistenceRow {
  const row = new Map<string, SqlValue>();
  row.set('local_path', 'attachments/session-a/a-thumb.jpg');
  row.set('attempt_count', 0);
  return row;
}

function indexOfSql(statements: Array<string>, prefix: string): number {
  for (let index = 0; index < statements.length; index += 1) {
    if (statements[index].indexOf(prefix) === 0) {
      return index;
    }
  }
  return -1;
}

async function flushMicrotasks(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

function expectThrow(operation: () => void, message: string): void {
  try {
    operation();
  } catch (_) {
    return;
  }
  throw new Error(message);
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface PersistenceContractCase {
  name: string;
  verify: () => void | Promise<void>;
}

export const PERSISTENCE_CONTRACT_CASES: Array<PersistenceContractCase> = [
  { name: 'migrates schema v0/v1/v2 to relay metadata v4 without credential columns', verify: verifySchemaMigrationIsVersionedAndIdempotent },
  { name: 'repairs a version-zero database with partially added v2-v4 columns', verify: verifySchemaRepairsVersionZeroPartialColumnMigration },
  { name: 'rolls back failed schema migration', verify: verifySchemaRollbackLeavesNoCommit },
  { name: 'maps typed rows and rejects malformed persisted data', verify: verifyTypedRowsRoundTripAndRejectMalformedRows },
  { name: 'rejects unsafe attachment cache paths', verify: verifyAttachmentPathPolicyRejectsEscapesAndUris },
  { name: 'queues cleanup and deletes session records child first', verify: verifyDeleteQueuesCleanupBeforeChildFirstDelete },
  { name: 'retains failed attachment cleanup for retry', verify: verifyCleanupFailureRemainsDurableForRetry },
  { name: 'removes normalized and thumbnail files during cleanup', verify: verifyCleanupRemovesFullAndThumbnailFiles },
  { name: 'recovers streams without resurrecting deleted records', verify: verifyFinalizationAndRecoveryCannotResurrectStreamingRows },
  { name: 'coalesces, flushes, and cancels streaming draft checkpoints', verify: verifyDraftCheckpointCoalescesFlushesAndCancels }
];
