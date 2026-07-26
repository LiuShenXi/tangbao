import { randomUUID } from 'node:crypto';
import type { EncryptedValue, Keyring } from './crypto.js';
import type { ModelKind, ProfileInput, ProfileProjection, ReasoningEffort } from './contracts.js';
import { RelayHttpError } from './errors.js';
import type { PostgresDatabase } from './db.js';
import type { UpstreamEgress } from './egress.js';

type ProfileRow = {
  id: string;
  kind: ModelKind;
  base_url: string;
  model_id: string;
  display_name: string;
  effort: ReasoningEffort;
  revision: number;
  key_ciphertext: Buffer;
  key_nonce: Buffer;
  key_tag: Buffer;
  key_version: number;
};

export type ProfileWithSecret = {
  projection: ProfileProjection;
  apiKey: string;
};

export class ProfileService {
  public constructor(
    private readonly database: PostgresDatabase,
    private readonly keyring: Keyring,
    private readonly egress: UpstreamEgress
  ) {}

  public async list(userId: string): Promise<ProfileProjection[]> {
    const result = await this.database.query<ProfileRow>(
      `SELECT id, kind, base_url, model_id, display_name, effort, revision,
              key_ciphertext, key_nonce, key_tag, key_version
       FROM model_profiles WHERE user_id = $1 ORDER BY kind`, [userId]
    );
    return result.rows.map(toProjection);
  }

  public async getWithSecret(userId: string, kind: ModelKind): Promise<ProfileWithSecret> {
    const result = await this.database.query<ProfileRow>(
      `SELECT id, kind, base_url, model_id, display_name, effort, revision,
              key_ciphertext, key_nonce, key_tag, key_version
       FROM model_profiles WHERE user_id = $1 AND kind = $2`, [userId, kind]
    );
    const profile = result.rows[0];
    if (profile === undefined) throw new RelayHttpError(409, 'profile_not_configured');
    const key = this.decryptProfileKey(profile);
    return { projection: toProjection(profile), apiKey: key };
  }

  public async put(userId: string, kind: ModelKind, input: ProfileInput): Promise<ProfileProjection> {
    let proposedKey = input.apiKey;
    try {
      proposedKey = await this.resolveProposedKey(userId, kind, proposedKey);
      const canonicalBaseUrl = await this.egress.validateProfile(input.baseUrl, proposedKey);
      const encrypted = this.keyring.encrypt(proposedKey);
      const result = await this.database.query<ProfileRow>(
        `INSERT INTO model_profiles (
           id, user_id, kind, base_url, model_id, display_name, effort, revision,
           key_ciphertext, key_nonce, key_tag, key_version
         ) VALUES ($1, $2, $3, $4, $5, $6, $7, 1, $8, $9, $10, $11)
         ON CONFLICT (user_id, kind) DO UPDATE SET
           base_url = EXCLUDED.base_url, model_id = EXCLUDED.model_id, display_name = EXCLUDED.display_name,
           effort = EXCLUDED.effort, revision = model_profiles.revision + 1,
           key_ciphertext = EXCLUDED.key_ciphertext, key_nonce = EXCLUDED.key_nonce,
           key_tag = EXCLUDED.key_tag, key_version = EXCLUDED.key_version, updated_at = now()
         RETURNING id, kind, base_url, model_id, display_name, effort, revision,
                   key_ciphertext, key_nonce, key_tag, key_version`,
        [
          randomUUID(), userId, kind, canonicalBaseUrl, input.modelId, input.displayName, input.effort,
          encrypted.ciphertext, encrypted.nonce, encrypted.tag, encrypted.version
        ]
      );
      const stored = result.rows[0];
      if (stored === undefined) throw new RelayHttpError(500, 'internal');
      return toProjection(stored);
    } finally {
      proposedKey = undefined;
    }
  }

  /** Validates exactly the submitted draft and intentionally performs no profile write. */
  public async validate(userId: string, kind: ModelKind, input: ProfileInput): Promise<void> {
    let proposedKey = input.apiKey;
    try {
      proposedKey = await this.resolveProposedKey(userId, kind, proposedKey);
      await this.egress.validateProfile(input.baseUrl, proposedKey);
    } finally {
      proposedKey = undefined;
    }
  }

  public async remove(userId: string, kind: ModelKind): Promise<void> {
    await this.database.query('DELETE FROM model_profiles WHERE user_id = $1 AND kind = $2', [userId, kind]);
  }

  public async rotateKeys(): Promise<number> {
    return this.database.transaction(async (client) => {
      const profiles = await client.query<ProfileRow>(
        `SELECT id, kind, base_url, model_id, display_name, effort, revision,
                key_ciphertext, key_nonce, key_tag, key_version
         FROM model_profiles FOR UPDATE SKIP LOCKED`
      );
      let count = 0;
      for (const profile of profiles.rows) {
        const rotated = this.keyring.rotate(toEncrypted(profile));
        await client.query(
          `UPDATE model_profiles SET key_ciphertext = $2, key_nonce = $3, key_tag = $4,
             key_version = $5, updated_at = now() WHERE id = $1`,
          [profile.id, rotated.ciphertext, rotated.nonce, rotated.tag, rotated.version]
        );
        count += 1;
      }
      return count;
    });
  }

  private decryptProfileKey(row: ProfileRow): string {
    const bytes = this.keyring.decrypt(toEncrypted(row));
    try {
      const key = bytes.toString('utf8');
      if (key.length === 0) throw new RelayHttpError(409, 'profile_not_configured');
      return key;
    } finally {
      bytes.fill(0);
    }
  }

  private async resolveProposedKey(userId: string, kind: ModelKind, supplied: string | undefined): Promise<string> {
    if (supplied !== undefined) {
      return supplied;
    }
    const result = await this.database.query<ProfileRow>(
      `SELECT id, kind, base_url, model_id, display_name, effort, revision,
              key_ciphertext, key_nonce, key_tag, key_version
       FROM model_profiles WHERE user_id = $1 AND kind = $2`, [userId, kind]
    );
    const existing = result.rows[0];
    if (existing === undefined) throw new RelayHttpError(400, 'profile_invalid');
    return this.decryptProfileKey(existing);
  }
}

function toEncrypted(row: ProfileRow): EncryptedValue {
  return {
    ciphertext: row.key_ciphertext,
    nonce: row.key_nonce,
    tag: row.key_tag,
    version: row.key_version
  };
}

function toProjection(row: ProfileRow): ProfileProjection {
  return {
    kind: row.kind,
    baseUrl: row.base_url,
    modelId: row.model_id,
    displayName: row.display_name,
    effort: row.effort,
    revision: row.revision,
    keyConfigured: true
  };
}
