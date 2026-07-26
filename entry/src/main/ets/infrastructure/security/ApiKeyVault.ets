import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import {
  AssetRecord,
  AssetStoreGateway,
  AssetVaultService,
  RefreshCredentialVaultService,
  Utf8Codec
} from './AssetVaultPolicy';

/**
 * Native Asset Store adapter. Credentials remain in the secure store across
 * routine app/process restarts. The app deliberately avoids persistent-after-
 * uninstall mode because local debug profiles cannot grant that permission.
 */
export class HarmonyAssetStoreGateway implements AssetStoreGateway {
  private readonly encoder: util.TextEncoder = new util.TextEncoder();

  async add(alias: string, secret: Uint8Array): Promise<void> {
    const attributes: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    attributes.set(asset.Tag.ALIAS, this.encoder.encodeInto(alias));
    attributes.set(asset.Tag.SECRET, secret);
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attributes.set(asset.Tag.AUTH_TYPE, asset.AuthType.NONE);
    attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.THROW_ERROR);
    await asset.add(attributes);
  }

  async update(alias: string, secret: Uint8Array): Promise<void> {
    const update: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    update.set(asset.Tag.SECRET, secret);
    await asset.update(this.aliasQuery(alias), update);
  }

  async queryAttributes(alias: string): Promise<Array<AssetRecord>> {
    const query = this.aliasQuery(alias);
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES);
    query.set(asset.Tag.RETURN_LIMIT, 1);
    return this.toRecords(await asset.query(query), false);
  }

  async querySecret(alias: string): Promise<Array<AssetRecord>> {
    const query = this.aliasQuery(alias);
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    query.set(asset.Tag.RETURN_LIMIT, 1);
    return this.toRecords(await asset.query(query), true);
  }

  async remove(alias: string): Promise<void> {
    await asset.remove(this.aliasQuery(alias));
  }

  private aliasQuery(alias: string): asset.AssetMap {
    const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, this.encoder.encodeInto(alias));
    return query;
  }

  private toRecords(records: Array<asset.AssetMap>, includeSecret: boolean): Array<AssetRecord> {
    const result: Array<AssetRecord> = [];
    for (let index = 0; index < records.length; index += 1) {
      const candidate = includeSecret ? records[index].get(asset.Tag.SECRET) : undefined;
      result.push({ secret: candidate instanceof Uint8Array ? candidate : undefined });
    }
    return result;
  }
}

class HarmonyUtf8Codec implements Utf8Codec {
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private readonly decoder: util.TextDecoder = new util.TextDecoder('utf-8');

  encode(value: string): Uint8Array {
    return this.encoder.encodeInto(value);
  }

  decode(value: Uint8Array): string {
    return this.decoder.decode(value);
  }
}

/** The concrete secure-store implementation used by the application container. */
export class ApiKeyVault extends AssetVaultService {
  constructor() {
    super(new HarmonyAssetStoreGateway(), new HarmonyUtf8Codec());
  }
}

/** Native secure-store adapter for the opaque relay refresh credential. */
export class RefreshTokenVault extends RefreshCredentialVaultService {
  constructor() {
    super(new HarmonyAssetStoreGateway(), new HarmonyUtf8Codec());
  }
}
