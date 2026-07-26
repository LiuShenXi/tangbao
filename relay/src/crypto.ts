import { createCipheriv, createDecipheriv, createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';

export type EncryptedValue = {
  ciphertext: Buffer;
  nonce: Buffer;
  tag: Buffer;
  version: number;
};

export class Keyring {
  public constructor(
    private readonly keys: ReadonlyMap<number, Buffer>,
    private readonly activeVersion: number
  ) {
    const active = this.keys.get(activeVersion);
    if (active === undefined || active.length !== 32) {
      throw new Error('invalid_keyring');
    }
  }

  public encrypt(value: Buffer | string): EncryptedValue {
    const nonce = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', this.activeKey(), nonce);
    const ciphertext = Buffer.concat([cipher.update(value), cipher.final()]);
    return { ciphertext, nonce, tag: cipher.getAuthTag(), version: this.activeVersion };
  }

  public decrypt(value: EncryptedValue): Buffer {
    const key = this.keys.get(value.version);
    if (key === undefined || value.nonce.length !== 12 || value.tag.length !== 16) {
      throw new Error('encrypted_value_invalid');
    }
    const decipher = createDecipheriv('aes-256-gcm', key, value.nonce);
    decipher.setAuthTag(value.tag);
    return Buffer.concat([decipher.update(value.ciphertext), decipher.final()]);
  }

  public rotate(value: EncryptedValue): EncryptedValue {
    const plaintext = this.decrypt(value);
    try {
      return this.encrypt(plaintext);
    } finally {
      plaintext.fill(0);
    }
  }

  private activeKey(): Buffer {
    const key = this.keys.get(this.activeVersion);
    if (key === undefined) {
      throw new Error('active_key_missing');
    }
    return key;
  }
}

export function hmacFingerprint(key: Buffer, value: string): string {
  return createHmac('sha256', key).update(value).digest('hex');
}

export function hashOpaqueToken(token: string): string {
  return createHash('sha256').update(token).digest('hex');
}

export function equalFingerprint(left: string, right: string): boolean {
  const a = Buffer.from(left, 'hex');
  const b = Buffer.from(right, 'hex');
  return a.length === b.length && timingSafeEqual(a, b);
}

export function randomOpaqueToken(): string {
  return randomBytes(32).toString('base64url');
}
