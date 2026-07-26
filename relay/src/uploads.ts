import { createHash, randomUUID } from 'node:crypto';
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import type { Keyring } from './crypto.js';
import type { PostgresDatabase } from './db.js';

type UploadRow = {
  id: string;
  mime_type: 'image/png' | 'image/jpeg' | 'image/webp';
  byte_size: number;
  path_ciphertext: Buffer;
  path_nonce: Buffer;
  path_tag: Buffer;
  path_version: number;
};

export type WorkerUpload = { id: string; mimeType: 'image/png' | 'image/jpeg' | 'image/webp'; content: Buffer };

export class EncryptedUploadStore {
  public constructor(
    private readonly database: PostgresDatabase,
    private readonly keyring: Keyring,
    private readonly directory: string,
    private readonly maxUploadBytes: number,
    private readonly retentionMs: number
  ) {}

  public async initialize(): Promise<void> {
    await mkdir(this.directory, { recursive: true, mode: 0o700 });
  }

  public async create(userId: string, mimeType: UploadRow['mime_type'], content: Buffer): Promise<{ uploadId: string; expiresAt: number }> {
    if (!isAllowedMime(mimeType) || content.length === 0 || content.length > this.maxUploadBytes) {
      throw new Error('upload_invalid');
    }
    const uploadId = randomUUID();
    const relativePath = `${uploadId}.bin`;
    const encryptedContent = this.keyring.encrypt(content);
    const packed = Buffer.concat([
      Buffer.from([encryptedContent.version >>> 24, encryptedContent.version >>> 16, encryptedContent.version >>> 8, encryptedContent.version]),
      encryptedContent.nonce,
      encryptedContent.tag,
      encryptedContent.ciphertext
    ]);
    const encryptedPath = this.keyring.encrypt(relativePath);
    const expiresAt = new Date(Date.now() + this.retentionMs);
    const path = this.absolutePath(relativePath);
    try {
      await writeFile(path, packed, { mode: 0o600, flag: 'wx' });
      await this.database.query(
        `INSERT INTO relay_uploads (
          id, user_id, mime_type, byte_size, sha256, path_ciphertext, path_nonce, path_tag, path_version, expires_at
        ) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)`,
        [
          uploadId, userId, mimeType, content.length, createHash('sha256').update(content).digest('hex'),
          encryptedPath.ciphertext, encryptedPath.nonce, encryptedPath.tag, encryptedPath.version, expiresAt
        ]
      );
      return { uploadId, expiresAt: expiresAt.getTime() };
    } catch (error) {
      await rm(path, { force: true }).catch(() => undefined);
      throw error;
    } finally {
      packed.fill(0);
      encryptedContent.ciphertext.fill(0);
    }
  }

  public async readForJob(jobId: string): Promise<WorkerUpload[]> {
    const result = await this.database.query<UploadRow>(
      `SELECT id, mime_type, byte_size, path_ciphertext, path_nonce, path_tag, path_version
       FROM relay_uploads WHERE job_id = $1 AND expires_at > now() ORDER BY created_at`, [jobId]
    );
    const uploads: WorkerUpload[] = [];
    try {
      for (const row of result.rows) {
        const relativePath = this.decryptPath(row);
        const packed = await readFile(this.absolutePath(relativePath));
        try {
          const content = this.unpack(packed);
          if (content.length !== row.byte_size) {
            content.fill(0);
            throw new Error('upload_length_mismatch');
          }
          uploads.push({ id: row.id, mimeType: row.mime_type, content });
        } finally {
          packed.fill(0);
        }
      }
      return uploads;
    } catch (error) {
      for (const upload of uploads) upload.content.fill(0);
      throw error;
    }
  }

  public async deleteEncryptedPaths(rows: readonly UploadRow[]): Promise<void> {
    await Promise.all(rows.map((row) => this.deleteEncryptedPath(row)));
  }

  public async deleteEncryptedPath(row: UploadRow): Promise<void> {
    const relativePath = this.decryptPath(row);
    await rm(this.absolutePath(relativePath), { force: true });
  }

  private unpack(packed: Buffer): Buffer {
    if (packed.length <= 32) throw new Error('upload_file_invalid');
    const version = packed.readUInt32BE(0);
    return this.keyring.decrypt({
      version,
      nonce: packed.subarray(4, 16),
      tag: packed.subarray(16, 32),
      ciphertext: packed.subarray(32)
    });
  }

  private decryptPath(row: UploadRow): string {
    const plain = this.keyring.decrypt({
      ciphertext: row.path_ciphertext,
      nonce: row.path_nonce,
      tag: row.path_tag,
      version: row.path_version
    });
    try {
      const relative = plain.toString('utf8');
      if (!/^[0-9a-f-]{36}\.bin$/i.test(relative)) throw new Error('upload_path_invalid');
      return relative;
    } finally {
      plain.fill(0);
    }
  }

  private absolutePath(relative: string): string {
    if (!/^[0-9a-f-]{36}\.bin$/i.test(relative)) throw new Error('upload_path_invalid');
    return join(this.directory, relative);
  }
}

function isAllowedMime(value: string): value is UploadRow['mime_type'] {
  return value === 'image/png' || value === 'image/jpeg' || value === 'image/webp';
}
