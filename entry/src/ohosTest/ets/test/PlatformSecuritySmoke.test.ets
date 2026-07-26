import { asset } from '@kit.AssetStoreKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import abilityDelegatorRegistry from '@ohos.app.ability.abilityDelegatorRegistry';
import { describe, it } from '@ohos/hypium';
import { ConnectionProbe, HttpProbeGateway, HttpProbeResponse } from '../../../main/ets/infrastructure/network/ConnectionProbe';
import { ApiKeyVaultPort } from '../../../main/ets/domain/ports/ChatPorts';
import { ModelKind } from '../../../main/ets/domain/model/ModelProfile';

/**
 * API 24 on-device smoke only. It uses a unique temporary Asset alias and a
 * generated non-production sentinel, then always removes both platform records. Nothing
 * from this test is displayed or written to application logs.
 */
export function platformSecuritySmokeSuite(): void {
  describe('Tangbao platform security smoke', () => {
    it('round-trips an isolated Asset Store record and Preferences file', 0, async () => {
      const suffix = Date.now().toString();
      const alias = 'tangbao.phase_d_smoke.' + suffix;
      const preferenceName = 'tangbao.phase_d_smoke.' + suffix;
      const sentinel = 'tangbao-phase-d-smoke-' + suffix;
      const encoder = new util.TextEncoder();
      let assetCreated = false;
      let cleanupFailed = false;
      try {
        const attributes: asset.AssetMap = new Map<asset.Tag, asset.Value>();
        attributes.set(asset.Tag.ALIAS, encoder.encodeInto(alias));
        attributes.set(asset.Tag.SECRET, encoder.encodeInto(sentinel));
        attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
        attributes.set(asset.Tag.AUTH_TYPE, asset.AuthType.NONE);
        attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.THROW_ERROR);
        await asset.add(attributes);
        assetCreated = true;

        const attributeQuery: asset.AssetMap = new Map<asset.Tag, asset.Value>();
        attributeQuery.set(asset.Tag.ALIAS, encoder.encodeInto(alias));
        attributeQuery.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES);
        attributeQuery.set(asset.Tag.RETURN_LIMIT, 1);
        const attributesOnly = await asset.query(attributeQuery);
        assertCondition(attributesOnly.length === 1, 'The temporary secure record was not found.');
        assertCondition(!attributesOnly[0].has(asset.Tag.SECRET), 'An attributes-only query must not return plaintext.');

        // This direct byte comparison is the test's outbound-request surrogate:
        // no plaintext is decoded, displayed, or logged.
        const requestQuery: asset.AssetMap = new Map<asset.Tag, asset.Value>();
        requestQuery.set(asset.Tag.ALIAS, encoder.encodeInto(alias));
        requestQuery.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
        requestQuery.set(asset.Tag.RETURN_LIMIT, 1);
        const requestRecords = await asset.query(requestQuery);
        const storedSecret = requestRecords.length === 1 ? requestRecords[0].get(asset.Tag.SECRET) : undefined;
        assertCondition(matchesBytes(storedSecret, encoder.encodeInto(sentinel)), 'The temporary secure record did not round-trip.');

        const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
        const store = await preferences.getPreferences(context, preferenceName);
        await store.put('phase_d_smoke_marker', 'ok');
        await store.flush();
        const marker = await store.get('phase_d_smoke_marker', '');
        assertCondition(marker === 'ok', 'The temporary Preferences value did not round-trip.');
      } finally {
        const context = abilityDelegatorRegistry.getAbilityDelegator().getAppContext();
        try {
          await preferences.deletePreferences(context, preferenceName);
        } catch (_) {
          cleanupFailed = true;
        }
        if (assetCreated) {
          const removeQuery: asset.AssetMap = new Map<asset.Tag, asset.Value>();
          removeQuery.set(asset.Tag.ALIAS, encoder.encodeInto(alias));
          try {
            await asset.remove(removeQuery);
          } catch (_) {
            cleanupFailed = true;
          }
        }
        assertCondition(!cleanupFailed, 'Temporary smoke-test records could not be removed.');
      }
    });
    it('builds a non-retained, status-only connection probe without a network call', 0, async () => {
      const gateway = new CapturingProbeGateway();
      const probe = new ConnectionProbe(new FakeProbeVault(), gateway);
      const result = await probe.probe({
        modelKind: 'terra',
        baseUrl: 'https://example.com/v1',
        modelId: 'gpt-5.6-terra',
        displayName: 'Terra',
        effort: 'medium',
        revision: 1,
        credentialOverride: 'test-only-credential'
      });
      assertCondition(result.status === 'connected', 'A successful status-only fake probe must report connected.');
      assertCondition(gateway.url === 'https://example.com/v1/responses', 'The probe must use the Responses endpoint.');
      assertCondition(
        gateway.body === '{"model":"gpt-5.6-terra","input":"ping","store":false}',
        'The probe must contain only the selected model, its fixed non-retained ping input, and no history, streaming, tools, or provider payload data.'
      );
    });
  });
}

class FakeProbeVault implements ApiKeyVaultPort {
  async has(_modelKind: ModelKind): Promise<boolean> { return false; }
  async set(_modelKind: ModelKind, _keyValue: string): Promise<void> {}
  async remove(_modelKind: ModelKind): Promise<void> {}
  async getForRequest(_modelKind: ModelKind): Promise<string | undefined> { return undefined; }
}

class CapturingProbeGateway implements HttpProbeGateway {
  url: string = '';
  body: string = '';

  async post(url: string, _authorization: string, body: string): Promise<HttpProbeResponse> {
    this.url = url;
    this.body = body;
    return { statusCode: 200 };
  }
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

function matchesBytes(value: asset.Value | undefined, expected: Uint8Array): boolean {
  if (!(value instanceof Uint8Array) || value.length !== expected.length) {
    return false;
  }
  for (let index = 0; index < value.length; index += 1) {
    if (value[index] !== expected[index]) {
      return false;
    }
  }
  return true;
}
