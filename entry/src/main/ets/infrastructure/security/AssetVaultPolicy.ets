import { AppError, appError } from '../../domain/common/AppError';
import { ModelKind } from '../../domain/model/ModelProfile';
import { ApiKeyVaultPort, RefreshCredentialVaultPort } from '../../domain/ports/ChatPorts';

export const SOL_KEY_ALIAS = 'tangbao.api_key.sol';
export const TERRA_KEY_ALIAS = 'tangbao.api_key.terra';
export const RELAY_REFRESH_TOKEN_ALIAS = 'tangbao.relay.refresh_token';

/** Official Asset Store error values, kept here so fakes do not import a Kit. */
export const ASSET_NOT_FOUND = 24000002;
export const ASSET_DUPLICATED = 24000003;
export const ASSET_ACCESS_DENIED = 24000004;
export const ASSET_STATUS_MISMATCH = 24000005;
export const ASSET_INVALID_ARGUMENT = 401;
export const ASSET_SERVICE_UNAVAILABLE = 24000001;

export interface AssetRecord {
  secret?: Uint8Array;
}

/** Narrow by design: an Asset Store browse/list capability is never exposed. */
export interface AssetStoreGateway {
  add(alias: string, secret: Uint8Array): Promise<void>;
  update(alias: string, secret: Uint8Array): Promise<void>;
  queryAttributes(alias: string): Promise<Array<AssetRecord>>;
  querySecret(alias: string): Promise<Array<AssetRecord>>;
  remove(alias: string): Promise<void>;
}

export interface Utf8Codec {
  encode(value: string): Uint8Array;
  decode(value: Uint8Array): string;
}

export class VaultFailure extends Error {
  readonly error: AppError;

  constructor(error: AppError) {
    super(error.message);
    this.error = error;
  }
}

/**
 * Fixed-model credential behavior shared by the native adapter and fake tests.
 * getForRequest is the only operation that can receive plaintext bytes.
 */
export class AssetVaultService implements ApiKeyVaultPort {
  private readonly assetStore: AssetStoreGateway;
  private readonly codec: Utf8Codec;

  constructor(assetStore: AssetStoreGateway, codec: Utf8Codec) {
    this.assetStore = assetStore;
    this.codec = codec;
  }

  async has(modelKind: ModelKind): Promise<boolean> {
    try {
      // Attribute-only query deliberately avoids requesting plaintext.
      return (await this.assetStore.queryAttributes(aliasForModel(modelKind))).length > 0;
    } catch (error) {
      if (hasCode(error, ASSET_NOT_FOUND)) {
        return false;
      }
      throw new VaultFailure(sanitizeAssetFailure(error));
    }
  }

  async set(modelKind: ModelKind, keyValue: string): Promise<void> {
    if (keyValue.length === 0) {
      throw new VaultFailure(appError('invalidRequest', 'Please enter a credential before saving.', false, 'credential_empty'));
    }
    const alias = aliasForModel(modelKind);
    const secret = this.codec.encode(keyValue);
    try {
      await this.assetStore.update(alias, secret);
      return;
    } catch (error) {
      if (!hasCode(error, ASSET_NOT_FOUND)) {
        throw new VaultFailure(sanitizeAssetFailure(error));
      }
    }
    try {
      await this.assetStore.add(alias, secret);
    } catch (error) {
      // A concurrent writer can win between update and add.
      if (hasCode(error, ASSET_DUPLICATED)) {
        try {
          await this.assetStore.update(alias, secret);
          return;
        } catch (retryError) {
          throw new VaultFailure(sanitizeAssetFailure(retryError));
        }
      }
      throw new VaultFailure(sanitizeAssetFailure(error));
    }
  }

  async remove(modelKind: ModelKind): Promise<void> {
    try {
      await this.assetStore.remove(aliasForModel(modelKind));
    } catch (error) {
      // Reset and cleanup actions must be safe to repeat.
      if (!hasCode(error, ASSET_NOT_FOUND)) {
        throw new VaultFailure(sanitizeAssetFailure(error));
      }
    }
  }

  async getForRequest(modelKind: ModelKind): Promise<string | undefined> {
    try {
      const records = await this.assetStore.querySecret(aliasForModel(modelKind));
      if (records.length === 0 || records[0].secret === undefined) {
        return undefined;
      }
      return this.codec.decode(records[0].secret);
    } catch (error) {
      if (hasCode(error, ASSET_NOT_FOUND)) {
        return undefined;
      }
      throw new VaultFailure(sanitizeAssetFailure(error));
    }
  }
}

/**
 * The sole persistent authentication value in the relay client. Access tokens
 * are deliberately absent: they are held only by the network session manager.
 */
export class RefreshCredentialVaultService implements RefreshCredentialVaultPort {
  private readonly assetStore: AssetStoreGateway;
  private readonly codec: Utf8Codec;

  constructor(assetStore: AssetStoreGateway, codec: Utf8Codec) {
    this.assetStore = assetStore;
    this.codec = codec;
  }

  async load(): Promise<string | undefined> {
    try {
      const records = await this.assetStore.querySecret(RELAY_REFRESH_TOKEN_ALIAS);
      if (records.length === 0 || records[0].secret === undefined) {
        return undefined;
      }
      return this.codec.decode(records[0].secret);
    } catch (error) {
      if (hasCode(error, ASSET_NOT_FOUND)) {
        return undefined;
      }
      throw new VaultFailure(sanitizeAssetFailure(error));
    }
  }

  async save(value: string): Promise<void> {
    if (value.trim().length === 0) {
      throw new VaultFailure(appError('authentication', 'The login session could not be saved.', false, 'session_empty'));
    }
    const secret = this.codec.encode(value);
    try {
      await this.assetStore.update(RELAY_REFRESH_TOKEN_ALIAS, secret);
      return;
    } catch (error) {
      if (!hasCode(error, ASSET_NOT_FOUND)) {
        throw new VaultFailure(sanitizeAssetFailure(error));
      }
    }
    try {
      await this.assetStore.add(RELAY_REFRESH_TOKEN_ALIAS, secret);
    } catch (error) {
      if (hasCode(error, ASSET_DUPLICATED)) {
        try {
          await this.assetStore.update(RELAY_REFRESH_TOKEN_ALIAS, secret);
          return;
        } catch (retryError) {
          throw new VaultFailure(sanitizeAssetFailure(retryError));
        }
      }
      throw new VaultFailure(sanitizeAssetFailure(error));
    }
  }

  async clear(): Promise<void> {
    try {
      await this.assetStore.remove(RELAY_REFRESH_TOKEN_ALIAS);
    } catch (error) {
      if (!hasCode(error, ASSET_NOT_FOUND)) {
        throw new VaultFailure(sanitizeAssetFailure(error));
      }
    }
  }
}

export function aliasForModel(modelKind: ModelKind): string {
  if (modelKind === 'sol') return SOL_KEY_ALIAS;
  if (modelKind === 'terra') return TERRA_KEY_ALIAS;
  return 'tangbao.api_key.grok-4.5';
}

/** Converts platform failures to stable, safe application errors only. */
export function sanitizeAssetFailure(error: Error): AppError {
  if (hasCode(error, ASSET_ACCESS_DENIED)) {
    return appError('storageFailure', 'Credential storage access was denied.', false, 'asset_access_denied');
  }
  if (hasCode(error, ASSET_STATUS_MISMATCH)) {
    return appError('storageFailure', 'Unlock the device before using saved credentials.', true, 'asset_device_locked');
  }
  if (hasCode(error, ASSET_SERVICE_UNAVAILABLE)) {
    return appError('storageFailure', 'Secure credential storage is temporarily unavailable.', true, 'asset_unavailable');
  }
  if (hasCode(error, ASSET_INVALID_ARGUMENT)) {
    return appError('storageFailure', 'Credential storage rejected the operation.', false, 'asset_invalid');
  }
  return appError('storageFailure', 'Credential storage could not complete the operation.', true, 'asset_failure');
}

interface CodedFailure extends Error {
  code?: number;
}

function hasCode(error: Error, expected: number): boolean {
  return (error as CodedFailure).code === expected;
}
