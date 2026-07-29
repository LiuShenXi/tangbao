# RDB Persistence and Attachment Cleanup

> Executable relational-store contract for local Tangbao conversation data.

## 1. Scope / Trigger

- **Trigger:** changing a table, migration, repository operation, attachment path, draft checkpoint, or deletion/cleanup behavior.
- **Scope:** `entry/src/main/ets/infrastructure/persistence/`; its public domain boundary is `ChatRepositoryPort` in `domain/ports/ChatPorts.ets`.
- `TangbaoDatabase` is the sole `@kit.ArkData` `relationalStore` owner. UI and application code receive entities and `ChatRepositoryPort`, never `RdbStore`, `ResultSet`, SQL rows, or filesystem paths.
- The current database is `tangbao-chat.db` at `TANGBAO_SCHEMA_VERSION = 7`. Migrations must preserve chat history: do not drop/recreate a database as recovery.

## 2. Signatures

```ts
// PersistenceContracts.ets
interface PersistenceGateway {
  execute(sql: string, args?: Array<SqlValue>): Promise<void>;
  query(sql: string, args?: Array<SqlValue>): Promise<Array<PersistenceRow>>;
  write<T>(operation: () => Promise<T>): Promise<T>;
  transaction<T>(operation: () => Promise<T>): Promise<T>;
}

// PersistenceSchema.ets
async function migrateTangbaoSchema(database: PersistenceGateway): Promise<void>;

// RelationalChatRepository.ets / ChatPorts.ets
createStreamingTurn(session, userMessage, assistantPlaceholder, attachments, ownerId): Promise<void>;
checkpointAssistantDraft(messageId, ownerId, text, updatedAt): Promise<void>;
finalizeAssistant(message, sources, activities, ownerId): Promise<void>;
deleteSession(sessionId): Promise<void>;
clearSessions(): Promise<void>;
```

Use SQL parameter arrays (`?` plus `SqlValue`) and the repository methods above. Do not expose generic table names or concatenate user/provider values into SQL.

## 3. Contracts

### Schema and versioning

`SCHEMA_V1_SQL` through `SCHEMA_V7_SQL` in `PersistenceContracts.ets` define the migration history:

| Version | Contract |
| --- | --- |
| v1 | `sessions`, `messages`, `attachments`, `search_sources`, `tool_activities`, `attachment_cleanup`, plus their indexes. `messages` retains role/status/model/usage fields; `attachments` retains metadata only. |
| v2 | Adds `messages.stream_owner` for active-run ownership without saving a provider response ID. |
| v3 | Adds `attachments.thumbnail_path`, `width`, `height`, and `byte_size`. Legacy zero dimensions are readable; all new normalized attachments have positive dimensions. |
| v4 | Adds nullable `messages.reasoning_summary` plus `relay_jobs`: opaque local assistant/client/relay identifiers, selected profile revision, cursor, and relay state. No legacy row is converted or uploaded. |
| v5 | Adds `relay_jobs.user_message_id`, bounded opaque `upload_ids`, and `acknowledged_at`. These associate an idempotent retry with its original turn/uploads and distinguish terminal delivery that still needs relay acknowledgement. |
| v6 | Rebuilds only `sessions` and `messages` in the same transaction to widen their `model_kind` CHECK to Grok, copies every existing row before the legacy tables are removed, then recreates their indexes. This is a constraint migration, not a database reset. |
| v7 | Adds non-null `relay_jobs.cancel_requested INTEGER NOT NULL DEFAULT 0`. It records a local Stop that arrives before the idempotent create response supplies a relay job id. It does not upload or rewrite legacy conversations. |

`migrateTangbaoSchema()` accepts only `PRAGMA user_version` 0 through 7; runs all needed statements and the version bump in one `transaction`; and rejects any other version as `PersistenceFailure('migration_unsupported')`. A version-zero store may already contain a subset of additive v2-v5/v7 columns after an interrupted open: rerun v1 `CREATE IF NOT EXISTS`, inspect each additive column with `PRAGMA table_info`, and add only missing columns. The v6 structural migration may replace only its two temporary table definitions after copying every row; it never deletes, overwrites, or resets chat history.

No RDB table or column may store API keys, bearer headers, Data URLs/Base64, picker URIs, raw provider payloads, or diagnostics. `Attachment` persists `normalized_path`/`thumbnail_path`, `mime_type`, dimensions, byte size, and origin only.

Relay metadata contains opaque ids/cursors, terminal status, and bounded typed tool activity only; the current worker does not persist provider reasoning text. Persist uploaded relay ids before `createJob`; reuse them after response-loss recovery rather than re-uploading image bytes. Apply only the next relay event sequence with the local text/tool/terminal update and cursor in one transaction. Duplicate sequences are no-ops; a gap triggers replay. ACK only after the terminal transaction commits; a failed ACK remains in `relay_jobs` for recovery.

`requestRelayCancellation(assistantMessageId, clientTurnId, requestedAt)` validates both opaque ids and a positive integer timestamp, then transactionally sets `cancel_requested = 1` for the matching non-terminal binding. It returns the full typed binding. `listRelaySubmissionCandidates()` must exclude an unbound `submitting` row where `cancel_requested = 1`; this prevents a cold start from submitting a turn that the user already stopped. A create request that was already in flight may subsequently bind the returned relay job only to call relay cancel; it must never begin replay as an active answer.

`TangbaoDatabase.NUMERIC_COLUMNS` is the API-24 ResultSet type boundary. Every SQLite INTEGER returned into a typed mapping must appear there, including v7 `cancel_requested`; otherwise `getString()` turns a valid `0/1` into an invalid relay binding and simultaneously blocks event application, Stop, and cold recovery.

### Transaction and stream ownership

- `TangbaoDatabase.write()` serializes mutations. `transaction()` obtains a native `relationalStore.Transaction` with `createTransaction()` and routes every transactional `execute`/`query` through that same object before commit/rollback. Do not open a transaction and then issue its statements through `RdbStore`: the reserved transaction connection can block those store-level operations and leave an apparently empty database.
- Create the session update, completed user row, streaming assistant placeholder, and attachments in one `createStreamingTurn()` transaction.
- `checkpointAssistantDraft()` is UPDATE-only and conditions on `id`, assistant role, `status = 'streaming'`, and matching `stream_owner`. It must never insert a row; a late checkpoint cannot resurrect a deleted/restarted response.
- `finalizeAssistant()` updates the owned streaming assistant, sources, activities, and usage in one transaction. Clear `stream_owner` only as part of finalization.
- `ChatOrchestrator` retains its active terminal-persistence gate until `finalizeAssistant()` settles. It must not accept a new send/session reload or publish idle controls while RDB can still return the streaming placeholder.
- If `finalizeAssistant()` throws after the final checkpoint, the orchestrator calls `recoverInterruptedStreams()`, publishes a typed `storageFailure` interruption with the retained text, and only then releases the gate. Reopening must never replace a visible answer with a stale `streaming` row.
- `DraftCheckpointController` coalesces the latest draft and writes after `DRAFT_CHECKPOINT_DELAY_MS = 750`. Flush before completion; cancel checkpoints on cancellation, deletion, restart, clear-all, or ownership change.

### Attachment paths and cleanup

- `validateAttachmentRelativePath()` permits only exactly `attachments/<sessionId>/<filename>` paths. Reject absolute/drive paths, backslashes, `.`/`..`, URI schemes, `file:`, and `data:`. Both `normalized_path` and `thumbnail_path` pass this check before write, read, removal, or queueing.
- Before deleting child rows, collect normalized/thumbnail paths and insert each with `INSERT OR IGNORE` into durable `attachment_cleanup` inside the same deletion transaction. Delete tool activities, sources, attachments, messages, then session rows.
- Filesystem removal happens only after commit, through `AttachmentCleanupWorker`. A successful deletion removes its queue row; failure increments `attempt_count` and reschedules with capped exponential backoff. Never roll back or restore deleted chat rows because a cache-file removal failed.

## 4. Validation & Error Matrix

| Condition | Result | Required behavior |
| --- | --- | --- |
| `user_version` is not 0–7, malformed, or unavailable | `PersistenceFailure('migration_unsupported' or 'storage_failure')` | Stop startup recovery; never wipe/recreate data. |
| `user_version = 0` but one or more v2–v5/v7 additive columns already exist | inspect columns and run only missing `ALTER TABLE` statements | Preserve rows and complete the schema in the same transaction. |
| Any migration statement fails | transaction rollback | Do not set `PRAGMA user_version = 7` or commit partial DDL. |
| Transaction is created but statements run through `RdbStore` instead of that `Transaction` | connection self-block / incomplete initialization | Route all operations through the active `Transaction`; never mix owners inside one transaction. |
| Row is missing/wrong type or enum/checkpoint inputs violate entity contract | `PersistenceFailure('invalid_row')` | Reject before leaking native data; no partial persistence. |
| Path is absolute, URI-like, escaping, malformed, or non-attachment directory | `PersistenceFailure('invalid_attachment_path')` | Do not persist/read/remove it. |
| Late checkpoint owner/status mismatches | zero-row UPDATE | Treat as safely stale; never INSERT. |
| Terminal state prepared while `finalizeAssistant()` is delayed | active run remains gated | Reject session reload/next send until the terminal row is durable, then publish idle. |
| `finalizeAssistant()` throws after a flushed checkpoint | recover owned streaming rows as interrupted | Retain the answer text, publish typed local-save failure, and allow a durable reopen/retry. |
| File removal fails after durable deletion transaction | update `attachment_cleanup` retry metadata | Keep RDB deletion; retry on a later drain/startup. |
| Native RDB/ResultSet error | `PersistenceFailure('storage_failure')` | Close ResultSet in `finally`; discard raw platform exception message. |
| Stop is requested before `relay_job_id` is bound | set `cancel_requested = 1` in the binding transaction | Do not include the row in cold-start submission candidates; an in-flight create is cancel-only after it binds. |

## 5. Good / Base / Bad Cases

- **Good:** migrate v2 to v3 transactionally, preserve every message and attachment path, then set `PRAGMA user_version = 3` only after both attachment columns are added.
- **Good:** a running assistant is checkpointed every 750 ms with its current `ownerId`; on `response.completed`, flush the final text then atomically save final usage, sources, and tool activities.
- **Good:** after a deliberate Stop before `createJob` responds, persist `cancel_requested = 1`; recovery skips that unbound `submitting` row instead of creating a new charge-producing job.
- **Base:** a v3 database opens without running DDL; a v1 legacy attachment maps with `width: 0`, `height: 0`, and `byteSize: 0` until a new normalized file is created.
- **Bad:** call `fileIo.unlink()` before the session-delete transaction commits. A rollback then loses an attachment referenced by a restored row.
- **Bad:** use `INSERT INTO messages` for a checkpoint or omit `stream_owner` from the UPDATE predicate. Either allows a stale stream to revive/overwrite a newer turn.
- **Bad:** add `api_key`, `data_url`, or an original picker URI to a table for convenience.
- **Bad:** call `beginTrans()` or `createTransaction()` and then use `store.executeSql()`/`store.querySql()` for the enclosed work.
- **Bad:** infer that an unbound `submitting` row is safe to submit after restart without first checking its durable cancellation intent.

## 6. Tests Required

Extend `entry/src/ohosTest/ets/test/PersistenceContractCases.ets` for every persistence change. Tests must assert:

- v0 through v6 migration to v7 is idempotent, transactional, preserves existing rows, repairs a version-zero partial column set without duplicate `ALTER TABLE`, and contains no credential column;
- v7 contains non-null `relay_jobs.cancel_requested` with default `0`; a pre-bind cancellation persists `1` and is absent from cold-start submission candidates;
- failed migration rolls back and never commits or advances `user_version`;
- entity row mappers reject invalid scalar values, enum values, and paths;
- `createStreamingTurn`, restart, checkpoint, finalization, interruption recovery, delete, and clear cannot recreate a stale assistant row;
- a blocked `finalizeAssistant()` keeps immediate session reload and the next send gated until the completed row is visible through the repository;
- a failed `finalizeAssistant()` converts the flushed streaming row to `interrupted`, retains its text, and reopens without hiding the answer;
- checkpoint coalescing uses 750 ms, flushes the last snapshot, and cancellation suppresses queued work;
- deletion queues normalized and thumbnail files before child-first row removal, while physical deletion begins only after commit; and
- cleanup retries survive an error and eventually remove both cache file variants.

Keep `PlatformPersistenceSmoke.test.ets` as the device-level assertion that native RDB and file cleanup work together. Run `.\scripts\build.ps1 -Task domainTests`; run the clean `.\scripts\build.ps1 -Task all` before a schema release.

## 7. Wrong vs Correct

### Wrong

```ts
await files.remove(attachment.normalizedPath);
await database.execute('DELETE FROM messages WHERE session_id = ' + sessionId);
await database.execute('PRAGMA user_version = 7');
```

### Correct

```ts
await database.transaction(async () => {
  await enqueueAttachmentPaths(paths, now); // attachment_cleanup is durable first
  await deleteChildrenThenSession(sessionId); // parameterized SQL in the repository
});
await cleanup.drain(); // after commit; failures remain queued for retry

// TangbaoDatabase internally binds execute/query to the same native
// relationalStore.Transaction created for this callback.

// Checkpoints update only the still-owned streaming row.
await database.execute(
  "UPDATE messages SET text = ?, updated_at = ? WHERE id = ? AND status = 'streaming' AND stream_owner = ?",
  [text, updatedAt, messageId, ownerId]
);
```
