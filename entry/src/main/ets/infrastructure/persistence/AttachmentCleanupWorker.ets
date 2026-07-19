import {
  AttachmentFileGateway,
  PersistenceFailure,
  PersistenceGateway,
  PersistenceRow,
  validateAttachmentRelativePath
} from './PersistenceContracts';

interface CleanupItem {
  localPath: string;
  attemptCount: number;
}

/**
 * File deletion is intentionally outside the RDB transaction. Failed removal
 * remains durable in attachment_cleanup and can be retried on later starts.
 */
export class AttachmentCleanupWorker {
  private readonly database: PersistenceGateway;
  private readonly files: AttachmentFileGateway;
  private draining: Promise<void> | undefined = undefined;

  constructor(database: PersistenceGateway, files: AttachmentFileGateway) {
    this.database = database;
    this.files = files;
  }

  async drain(now: number = Date.now()): Promise<void> {
    if (this.draining === undefined) {
      this.draining = this.drainDue(now).finally((): void => {
        this.draining = undefined;
      });
    }
    return this.draining;
  }

  private async drainDue(now: number): Promise<void> {
    const rows = await this.database.query(
      'SELECT local_path, attempt_count FROM attachment_cleanup WHERE next_attempt_at <= ? ORDER BY next_attempt_at ASC',
      [now]
    );
    for (let index = 0; index < rows.length; index += 1) {
      const item = mapCleanupItem(rows[index]);
      try {
        await this.files.remove(item.localPath);
        await this.database.write(async (): Promise<void> => {
          await this.database.execute('DELETE FROM attachment_cleanup WHERE local_path = ?', [item.localPath]);
        });
      } catch (_) {
        const nextAttemptCount = item.attemptCount + 1;
        await this.database.write(async (): Promise<void> => {
          await this.database.execute(
            'UPDATE attachment_cleanup SET attempt_count = ?, next_attempt_at = ? WHERE local_path = ?',
            [nextAttemptCount, now + retryDelay(nextAttemptCount), item.localPath]
          );
        });
      }
    }
  }
}

function mapCleanupItem(row: PersistenceRow): CleanupItem {
  const localPath = row.get('local_path');
  const attemptCount = row.get('attempt_count');
  if (typeof localPath !== 'string' || typeof attemptCount !== 'number') {
    throw new PersistenceFailure('invalid_row');
  }
  return {
    localPath: validateAttachmentRelativePath(localPath),
    attemptCount: attemptCount
  };
}

function retryDelay(attemptCount: number): number {
  const exponent = attemptCount > 6 ? 6 : attemptCount;
  return 1000 * Math.pow(2, exponent);
}
