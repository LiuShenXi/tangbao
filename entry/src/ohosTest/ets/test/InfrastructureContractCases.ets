import {
  ASSET_DUPLICATED,
  ASSET_NOT_FOUND,
  ASSET_SERVICE_UNAVAILABLE,
  AssetRecord,
  AssetStoreGateway,
  AssetVaultService,
  Utf8Codec,
  VaultFailure,
  aliasForModel
} from '../../../main/ets/infrastructure/security/AssetVaultPolicy';
import {
  AppSettingsRepository,
  DEFAULT_SERVICE_BASE_URL,
  PreferenceStore,
  PreferencesFailure,
  SETTINGS_KEYS
} from '../../../main/ets/infrastructure/preferences/PreferencePolicy';

class FakeAssetGateway implements AssetStoreGateway {
  readonly attributesQueries: Array<string> = [];
  readonly secretQueries: Array<string> = [];
  readonly adds: Array<string> = [];
  readonly updates: Array<string> = [];
  readonly removes: Array<string> = [];
  private readonly values: Map<string, Uint8Array> = new Map<string, Uint8Array>();
  private duplicateNextAdd = false;
  private failNextAdd = false;

  prepareDuplicateRace(): void {
    this.duplicateNextAdd = true;
  }

  prepareSanitizedFailure(): void {
    this.failNextAdd = true;
  }

  async add(alias: string, secret: Uint8Array): Promise<void> {
    this.adds.push(alias);
    if (this.failNextAdd) {
      this.failNextAdd = false;
      throw codedError(ASSET_SERVICE_UNAVAILABLE, 'fixture-only asset failure detail');
    }
    if (this.duplicateNextAdd) {
      this.duplicateNextAdd = false;
      this.values.set(alias, secret);
      throw codedError(ASSET_DUPLICATED, 'fixture-only failure detail');
    }
    this.values.set(alias, secret);
  }

  async update(alias: string, secret: Uint8Array): Promise<void> {
    this.updates.push(alias);
    if (!this.values.has(alias)) {
      throw codedError(ASSET_NOT_FOUND, 'fixture-only failure detail');
    }
    this.values.set(alias, secret);
  }

  async queryAttributes(alias: string): Promise<Array<AssetRecord>> {
    this.attributesQueries.push(alias);
    return this.values.has(alias) ? [{}] : [];
  }

  async querySecret(alias: string): Promise<Array<AssetRecord>> {
    this.secretQueries.push(alias);
    const value = this.values.get(alias);
    return value === undefined ? [] : [{ secret: value }];
  }

  async remove(alias: string): Promise<void> {
    this.removes.push(alias);
    if (!this.values.delete(alias)) {
      throw codedError(ASSET_NOT_FOUND, 'fixture-only failure detail');
    }
  }
}

class FakeUtf8Codec implements Utf8Codec {
  encode(value: string): Uint8Array {
    const output = new Uint8Array(value.length);
    for (let index = 0; index < value.length; index += 1) {
      output[index] = value.charCodeAt(index);
    }
    return output;
  }

  decode(value: Uint8Array): string {
    let output = '';
    for (let index = 0; index < value.length; index += 1) {
      output += String.fromCharCode(value[index]);
    }
    return output;
  }
}

class FakePreferenceStore implements PreferenceStore {
  readonly strings: Map<string, string> = new Map<string, string>();
  readonly booleans: Map<string, boolean> = new Map<string, boolean>();
  flushes = 0;
  failNextFlush = false;

  async has(key: string): Promise<boolean> {
    return this.strings.has(key) || this.booleans.has(key);
  }

  async getString(key: string, fallback: string): Promise<string> {
    return this.strings.has(key) ? this.strings.get(key)! : fallback;
  }

  async getBoolean(key: string, fallback: boolean): Promise<boolean> {
    return this.booleans.has(key) ? this.booleans.get(key)! : fallback;
  }

  async putString(key: string, value: string): Promise<void> {
    this.strings.set(key, value);
  }

  async putBoolean(key: string, value: boolean): Promise<void> {
    this.booleans.set(key, value);
  }

  async clear(): Promise<void> {
    this.strings.clear();
    this.booleans.clear();
  }

  async flush(): Promise<void> {
    if (this.failNextFlush) {
      this.failNextFlush = false;
      throw new Error('fixture-only preference failure detail');
    }
    this.flushes += 1;
  }
}

export async function verifyVaultUsesFixedAliasesAndAttributeOnlyPresenceCheck(): Promise<void> {
  const gateway = new FakeAssetGateway();
  const vault = new AssetVaultService(gateway, new FakeUtf8Codec());
  await vault.set('terra', 'phase-d-non-production-sentinel');
  assertCondition(await vault.has('terra'), 'The saved Terra credential must be reported as configured.');
  assertCondition(gateway.attributesQueries.length === 1, 'has must use an attributes-only query.');
  assertCondition(gateway.secretQueries.length === 0, 'has must not decrypt the credential.');
  assertCondition(gateway.adds[0] === aliasForModel('terra'), 'Only the fixed Terra alias may be written.');
  assertCondition(gateway.attributesQueries[0] === aliasForModel('terra'), 'Presence checks must remain scoped to one fixed alias.');
  const requestCredential = await vault.getForRequest('terra');
  assertCondition(requestCredential === 'phase-d-non-production-sentinel', 'Only the request operation may retrieve the saved credential.');
  assertCondition(gateway.secretQueries.length === 1, 'Plaintext access must remain limited to the request operation.');
}

export async function verifyVaultHandlesUpdateAddRaceAndIdempotentRemove(): Promise<void> {
  const gateway = new FakeAssetGateway();
  gateway.prepareDuplicateRace();
  const vault = new AssetVaultService(gateway, new FakeUtf8Codec());
  await vault.set('sol', 'phase-d-non-production-sentinel');
  assertCondition(gateway.adds.length === 1 && gateway.updates.length === 2, 'A duplicate add race must retry the update.');
  await vault.remove('sol');
  await vault.remove('sol');
  assertCondition(gateway.removes.length === 2, 'Removing a missing fixed alias must be idempotent.');
}

export async function verifyVaultErrorsAreSanitized(): Promise<void> {
  const gateway = new FakeAssetGateway();
  const vault = new AssetVaultService(gateway, new FakeUtf8Codec());
  let failure: VaultFailure | undefined = undefined;
  try {
    await vault.set('terra', '');
  } catch (error) {
    if (error instanceof VaultFailure) {
      failure = error;
    }
  }
  assertCondition(failure !== undefined, 'An invalid credential write must use a typed vault failure.');
  assertCondition(failure!.error.code === 'credential_empty', 'Only a sanitized stable error code may leave the vault.');
  assertCondition(failure!.error.message.indexOf('sentinel') < 0, 'Safe vault errors must not include an input value.');

  const rawFailureGateway = new FakeAssetGateway();
  rawFailureGateway.prepareSanitizedFailure();
  const rawFailureVault = new AssetVaultService(rawFailureGateway, new FakeUtf8Codec());
  let storageFailure: VaultFailure | undefined = undefined;
  try {
    await rawFailureVault.set('sol', 'phase-d-non-production-sentinel');
  } catch (error) {
    if (error instanceof VaultFailure) {
      storageFailure = error;
    }
  }
  assertCondition(storageFailure !== undefined, 'Platform vault failures must use a typed safe error.');
  assertCondition(storageFailure!.error.code === 'asset_unavailable', 'Platform vault failures must retain only a stable safe code.');
  assertCondition(storageFailure!.error.message.indexOf('fixture-only') < 0, 'Vault errors must not expose native failure details.');
}

export async function verifyPreferencesEnforceStrictHttpsAndPersistOnlySettings(): Promise<void> {
  const store = new FakePreferenceStore();
  const settings = new AppSettingsRepository(store);
  const defaults = await settings.load();
  assertCondition(defaults.lastModelKind === 'terra', 'Fresh settings must default to Terra.');
  assertCondition(defaults.terraEffort === 'medium' && defaults.solEffort === 'medium', 'Fresh settings must default to medium effort.');
  const canonical = await settings.saveBaseUrl(' HTTPS://Example.COM/v1/// ');
  assertCondition(canonical === 'https://example.com/v1', 'Saved service URLs must be canonical HTTPS roots.');
  await expectPreferenceFailure(settings.saveBaseUrl('http://example.com'), 'Plain HTTP must be rejected.');
  await expectPreferenceFailure(settings.saveBaseUrl('https://user:pass@example.com'), 'URL user information must be rejected.');
  await expectPreferenceFailure(settings.saveBaseUrl('https://example.com/v1?x=1'), 'URL queries must be rejected.');
  await expectPreferenceFailure(settings.saveBaseUrl('https://example.com/v1#part'), 'URL fragments must be rejected.');

  await settings.saveOnboardingComplete(true);
  await settings.saveLastModel('sol');
  await settings.saveEffort('sol', 'xhigh');
  await settings.saveEditableModelDetails('sol', 'custom-sol', 'My Sol');
  const loaded = await settings.load();
  assertCondition(loaded.lastModelKind === 'sol' && loaded.solEffort === 'xhigh', 'Model state must round-trip through Preferences.');
  assertCondition(loaded.sol.modelId === 'custom-sol' && loaded.sol.displayName === 'My Sol', 'Only editable model details may persist.');
  assertCondition(store.flushes >= 5, 'Every settings write must be flushed.');
  assertCondition(SETTINGS_KEYS.baseUrl === 'service_base_url', 'Settings keys are explicit non-secret metadata only.');
}

export async function verifyPreferencesErrorsAreSanitized(): Promise<void> {
  const store = new FakePreferenceStore();
  store.failNextFlush = true;
  const settings = new AppSettingsRepository(store);
  try {
    await settings.saveLastModel('sol');
  } catch (error) {
    assertCondition(error instanceof PreferencesFailure, 'Preference failures must use a typed safe error.');
    assertCondition(error.code === 'storage_failure', 'Preference failures must retain only the safe storage code.');
    assertCondition(error.message.indexOf('fixture-only') < 0, 'Preference failures must not expose native failure details.');
    return;
  }
  throw new Error('Preference write failure should have been reported.');
}

export async function verifyInvalidStoredBaseUrlFallsBackSafely(): Promise<void> {
  const store = new FakePreferenceStore();
  store.strings.set(SETTINGS_KEYS.baseUrl, 'http://unsafe.example');
  const repository = new AppSettingsRepository(store);
  const loaded = await repository.load();
  assertCondition(loaded.baseUrl === DEFAULT_SERVICE_BASE_URL, 'Invalid stored URLs must not become request roots.');
  const bootstrap = await repository.loadForBootstrap();
  assertCondition(!bootstrap.hasStrictBaseUrl, 'A fallback display value must not make the root boot gate Ready.');
  await repository.clearAll();
  assertCondition(!(await repository.loadForBootstrap()).hasStrictBaseUrl, 'A reset must leave the strict root URL absent.');
}

function codedError(code: number, message: string): Error {
  return new FixtureCodedError(code, message);
}

class FixtureCodedError extends Error {
  readonly code: number;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

async function expectPreferenceFailure(operation: Promise<string>, description: string): Promise<void> {
  try {
    await operation;
  } catch (error) {
    assertCondition(error instanceof PreferencesFailure, description);
    return;
  }
  throw new Error(description);
}

function assertCondition(condition: boolean, description: string): void {
  if (!condition) {
    throw new Error(description);
  }
}

export interface InfrastructureContractCase {
  name: string;
  verify: () => Promise<void>;
}

export const INFRASTRUCTURE_CONTRACT_CASES: Array<InfrastructureContractCase> = [
  { name: 'uses fixed aliases and attributes-only configured checks', verify: verifyVaultUsesFixedAliasesAndAttributeOnlyPresenceCheck },
  { name: 'handles vault update-add races and idempotent removal', verify: verifyVaultHandlesUpdateAddRaceAndIdempotentRemove },
  { name: 'sanitizes vault failure details', verify: verifyVaultErrorsAreSanitized },
  { name: 'validates and flushes non-secret preferences', verify: verifyPreferencesEnforceStrictHttpsAndPersistOnlySettings },
  { name: 'sanitizes preference failure details', verify: verifyPreferencesErrorsAreSanitized },
  { name: 'falls back from an invalid persisted service address', verify: verifyInvalidStoredBaseUrlFallsBackSafely }
];
