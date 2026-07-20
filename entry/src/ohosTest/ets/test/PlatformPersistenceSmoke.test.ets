import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import abilityDelegatorRegistry from '@ohos.app.ability.abilityDelegatorRegistry';
import { describe, it } from '@ohos/hypium';
import { AttachmentCleanupWorker } from '../../../main/ets/infrastructure/persistence/AttachmentCleanupWorker';
import { AttachmentFileStore } from '../../../main/ets/infrastructure/persistence/AttachmentFileStore';
import { RelationalChatRepository } from '../../../main/ets/infrastructure/persistence/RelationalChatRepository';
import { TangbaoDatabase } from '../../../main/ets/infrastructure/persistence/TangbaoDatabase';
import {
  Attachment,
  ChatMessage,
  ChatSession,
  MessageRole,
  MessageStatus,
  SearchSource,
  ToolActivity
} from '../../../main/ets/domain/chat/ChatEntities';

/**
 * API 24 emulator smoke for the actual production adapters. It starts from a
 * temporary user-version-zero database with partially migrated rows, then removes its
 * entire database and attachment file in finally. It neither reads nor alters
 * the application's normal Tangbao database.
 */
export function platformPersistenceSmokeSuite(): void {
  describe('Tangbao relational persistence smoke', () => {
    it('repairs a user-version-zero partial store and cleans a complete temporary chat turn', 0, async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const suffix = Date.now().toString();
      const databaseName = 'tangbao.phase_d_rdb_smoke.' + suffix + '.db';
      const sessionId = 'phase-d-session-' + suffix;
      const recoverySessionId = 'phase-d-recovery-' + suffix;
      const attachmentId = 'phase-d-attachment-' + suffix;
      const attachmentRelativePath = 'attachments/' + sessionId + '/phase-d-' + suffix + '.jpg';
      const attachmentAbsolutePath = context.filesDir + '/' + attachmentRelativePath;
      const config: relationalStore.StoreConfig = {
        name: databaseName,
        securityLevel: relationalStore.SecurityLevel.S3,
        allowRebuild: false
      };
      let temporaryFileCreated = false;
      try {
        await seedVersionZeroPartialStore(context, config, suffix);
        await createTemporaryAttachmentFile(context.filesDir, attachmentAbsolutePath);
        temporaryFileCreated = true;

        const database = new TangbaoDatabase(context, databaseName);
        const repository = new RelationalChatRepository(
          database,
          new AttachmentCleanupWorker(database, new AttachmentFileStore(context))
        );
        await database.initialize();

        const preserved = await repository.getSession('phase-d-preserved-' + suffix);
        const preservedMessages = await repository.listMessages('phase-d-preserved-' + suffix);
        assertCondition(
          preserved !== undefined && preservedMessages.length === 1 && preservedMessages[0].id === 'phase-d-preserved-message-' + suffix,
          'Repairing a version-zero partial migration must preserve existing session and message rows.'
        );

        await repository.createStreamingTurn(
          session(sessionId, 10),
          message('phase-d-user-' + suffix, sessionId, 'user', 'completed', 11),
          message('phase-d-assistant-' + suffix, sessionId, 'assistant', 'streaming', 12),
          [attachment(attachmentId, 'phase-d-user-' + suffix, attachmentRelativePath, 13)],
          'phase-f3-owner-' + suffix
        );
        await repository.finalizeAssistant(
          message('phase-d-assistant-' + suffix, sessionId, 'assistant', 'completed', 14),
          [source('phase-d-source-' + suffix, 'phase-d-assistant-' + suffix)],
          [activity('phase-d-tool-' + suffix, 'phase-d-assistant-' + suffix, 15)],
          'phase-f3-owner-' + suffix
        );
        const loaded = await repository.loadSession(sessionId);
        assertCondition(
          loaded !== undefined && loaded.messages.length === 2 && loaded.attachments.length === 1 &&
          loaded.sources.length === 1 && loaded.activities.length === 1,
          'Session, message, attachment, source, and tool records must round-trip through RDB.'
        );

        await repository.createStreamingTurn(
          session(recoverySessionId, 20),
          message('phase-d-recovery-user-' + suffix, recoverySessionId, 'user', 'completed', 21),
          message('phase-d-recovery-assistant-' + suffix, recoverySessionId, 'assistant', 'streaming', 22),
          [],
          'phase-f3-recovery-owner-' + suffix
        );
        const recovered = await repository.recoverInterruptedStreams();
        const recoveryMessages = await repository.listMessages(recoverySessionId);
        assertCondition(
          recovered === 1 && recoveryMessages.length === 2 && recoveryMessages[1].status === 'interrupted',
          'Streaming rows must recover to interrupted with a numeric aggregate result.'
        );

        await repository.deleteSession(sessionId);
        await repository.checkpointAssistantDraft('phase-d-assistant-' + suffix, 'phase-f3-owner-' + suffix, 'late', 30);
        assertCondition(
          (await repository.getSession(sessionId)) === undefined && !(await fileIo.access(attachmentAbsolutePath)),
          'Delete must remove the temporary row and attachment without allowing a late checkpoint to recreate it.'
        );
        await repository.deleteSession(recoverySessionId);
        temporaryFileCreated = false;
      } finally {
        if (temporaryFileCreated && await fileIo.access(attachmentAbsolutePath)) {
          try {
            await fileIo.unlink(attachmentAbsolutePath);
          } catch (_) {
            // The final database deletion still removes the isolated RDB state.
          }
        }
        await relationalStore.deleteRdbStore(context, config);
      }
    });
    it('stages an isolated picker-style URI through async file copy with size validation', 0, async () => {
      const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
      const suffix = Date.now().toString();
      const sourcePath = context.filesDir + '/tangbao.phase_h_picker_source.' + suffix + '.tmp';
      const store = new AttachmentFileStore(context);
      let stagedPath: string | undefined = undefined;
      let sourceCreated = false;
      try {
        await createTemporaryAttachmentFile(context.filesDir, sourcePath);
        sourceCreated = true;
        const sourceSize = (await fileIo.stat(sourcePath)).size;
        const staged = await store.copyPickerUri(
          fileUri.getUriFromPath(sourcePath),
          'picker-session-' + suffix,
          'picker-copy-' + suffix
        );
        stagedPath = staged.relativePath;
        const stagedSize = (await fileIo.stat(staged.absolutePath)).size;
        assertCondition(
          sourceSize > 0 && stagedSize === sourceSize,
          'A picker URI must copy asynchronously into owned staging with the exact source size.'
        );
      } finally {
        let cleanupFailed = false;
        if (stagedPath !== undefined) {
          try {
            await store.remove(stagedPath);
          } catch (_) {
            cleanupFailed = true;
          }
        }
        if (sourceCreated && await fileIo.access(sourcePath)) {
          try {
            await fileIo.unlink(sourcePath);
          } catch (_) {
            cleanupFailed = true;
          }
        }
        assertCondition(!cleanupFailed, 'Temporary picker-copy smoke files could not be removed.');
      }
    });
  });
}

async function seedVersionZeroPartialStore(context: common.Context, config: relationalStore.StoreConfig, suffix: string): Promise<void> {
  const store = await relationalStore.getRdbStore(context, config);
  try {
    await store.executeSql(
      'CREATE TABLE sessions (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, model_kind TEXT NOT NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)'
    );
    await store.executeSql(
      "CREATE TABLE messages (id TEXT PRIMARY KEY NOT NULL, session_id TEXT NOT NULL, role TEXT NOT NULL, text TEXT NOT NULL, status TEXT NOT NULL, model_kind TEXT NULL, model_id TEXT NULL, reasoning_effort TEXT NULL, input_tokens INTEGER NULL, output_tokens INTEGER NULL, total_tokens INTEGER NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, stream_owner TEXT NULL)"
    );
    await store.executeSql(
      "CREATE TABLE attachments (id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL, origin TEXT NOT NULL, mime_type TEXT NOT NULL, normalized_path TEXT NOT NULL, thumbnail_path TEXT NULL, width INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)"
    );
    await store.executeSql(
      'INSERT INTO sessions (id, title, model_kind, created_at, updated_at) VALUES (?, ?, ?, ?, ?)',
      ['phase-d-preserved-' + suffix, 'preserved', 'terra', 1, 1]
    );
    await store.executeSql(
      'INSERT INTO messages (id, session_id, role, text, status, model_kind, model_id, reasoning_effort, input_tokens, output_tokens, total_tokens, created_at, updated_at, stream_owner) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      ['phase-d-preserved-message-' + suffix, 'phase-d-preserved-' + suffix, 'user', 'preserved', 'completed', 'terra', 'temporary-model', 'medium', 1, 1, 2, 1, 1, 'legacy-owner']
    );
    await store.executeSql('PRAGMA user_version = 0');
  } finally {
    await store.close();
  }
}

async function createTemporaryAttachmentFile(filesDir: string, path: string): Promise<void> {
  const separator = path.lastIndexOf('/');
  const directory = separator < 0 ? filesDir + '/attachments' : path.substring(0, separator);
  if (!(await fileIo.access(directory))) {
    await fileIo.mkdir(directory, true);
  }
  const file = await fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    await fileIo.write(file.fd, 'rdb-smoke');
  } finally {
    await fileIo.close(file);
  }
}

function session(id: string, timestamp: number): ChatSession {
  return { id: id, title: 'temporary', modelKind: 'terra', createdAt: timestamp, updatedAt: timestamp };
}

function message(
  id: string,
  sessionId: string,
  role: MessageRole,
  status: MessageStatus,
  timestamp: number
): ChatMessage {
  return {
    id: id, sessionId: sessionId, role: role, text: status === 'streaming' ? '' : 'temporary', status: status, modelKind: 'terra',
    modelId: 'temporary-model', reasoningEffort: 'medium', inputTokens: 1, outputTokens: 1, totalTokens: 2,
    createdAt: timestamp, updatedAt: timestamp
  };
}

function attachment(id: string, messageId: string, path: string, timestamp: number): Attachment {
  return {
    id: id, messageId: messageId, origin: 'photo', mimeType: 'application/octet-stream', normalizedPath: path,
    width: 1, height: 1, byteSize: 9, createdAt: timestamp
  };
}

function source(id: string, messageId: string): SearchSource {
  return { id: id, messageId: messageId, title: 'temporary', url: 'https://example.invalid', domain: 'example.invalid' };
}

function activity(id: string, messageId: string, timestamp: number): ToolActivity {
  return { id: id, messageId: messageId, kind: 'webSearch', displayText: 'temporary', status: 'completed', createdAt: timestamp };
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}
