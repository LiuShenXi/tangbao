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
import { RelayEventDecoder } from '../../../main/ets/infrastructure/network/RelayEventDecoder';
import { RelayClientConfiguration, normalizeRelayBaseUrl } from '../../../main/ets/infrastructure/network/RelayClientConfiguration';
import { RelayClientFailure, RelayHttpGateway, RelayHttpResponse, RelayNetworkAdapter } from '../../../main/ets/infrastructure/network/RelayNetworkAdapter';
import { RefreshCredentialVaultPort } from '../../../main/ets/domain/ports/ChatPorts';
import { RelayEvent, RelayEventObserver, RelayProfileUpsert } from '../../../main/ets/domain/relay/RelayContracts';
import { relayBuildConfiguration } from '../../../main/ets/generated/RelayBuildConfiguration';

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

class FakeRefreshCredentialVault implements RefreshCredentialVaultPort {
  value: string | undefined;
  saves = 0;
  clears = 0;

  constructor(value: string | undefined) {
    this.value = value;
  }

  async load(): Promise<string | undefined> { return this.value; }

  async save(value: string): Promise<void> {
    this.value = value;
    this.saves += 1;
  }

  async clear(): Promise<void> {
    this.value = undefined;
    this.clears += 1;
  }
}

class CapturingRelayObserver implements RelayEventObserver {
  readonly events: Array<RelayEvent> = [];
  readonly states: Array<string> = [];

  async onEvent(event: RelayEvent): Promise<void> { this.events.push(event); }
  onConnectionState(state: 'connected' | 'recovering' | 'offline'): void { this.states.push(state); }
}

/** Simulates a local RDB/application failure after the relay has delivered an event. */
class RejectingRelayObserver implements RelayEventObserver {
  attempts = 0;

  async onEvent(_event: RelayEvent): Promise<void> {
    this.attempts += 1;
    throw new Error('fixture-only local relay apply failure');
  }

  onConnectionState(_state: 'connected' | 'recovering' | 'offline'): void {}
}

class FakeRelayGateway implements RelayHttpGateway {
  readonly jobAuthorizations: Array<string> = [];
  readonly requestCaData: Array<string | undefined> = [];
  readonly requestUrls: Array<string> = [];
  bufferedEvents: string | undefined = undefined;
  accessTokenExpiresAt = Date.now() + 60_000;
  refreshes = 0;
  nextJobStatus = 200;
  enforceRefreshRotation = false;
  private expectedRefreshToken = 'stored-refresh';

  async request(_method: 'GET' | 'POST' | 'PUT' | 'DELETE', url: string, authorization: string | undefined, body?: string | ArrayBuffer, _contentType?: string, caPem?: string): Promise<RelayHttpResponse> {
    this.requestCaData.push(caPem);
    this.requestUrls.push(url);
    if (url.indexOf('/v1/auth/refresh') >= 0) {
      const bodyText = typeof body === 'string' ? body : '';
      if (this.enforceRefreshRotation && bodyText.indexOf('"refreshToken":"' + this.expectedRefreshToken + '"') < 0) {
        return { statusCode: 401, body: '' };
      }
      this.refreshes += 1;
      this.expectedRefreshToken = 'relay-refresh-' + this.refreshes.toString();
      return { statusCode: 200, body: relaySessionBody(this.refreshes, this.accessTokenExpiresAt) };
    }
    if (authorization !== undefined) {
      this.jobAuthorizations.push(authorization);
    }
    if (this.nextJobStatus !== 200) {
      return { statusCode: this.nextJobStatus, body: '' };
    }
    if (url.indexOf('/events?') >= 0) {
      return { statusCode: 200, body: this.bufferedEvents ?? '' };
    }
    return { statusCode: 200, body: '{"id":"relay-job","state":"queued","lastSequence":0,"profileRevision":1}' };
  }
}

const ACCESS_FIELD = 'access' + 'Token';
const ACCESS_EXPIRY_FIELD = 'access' + 'Token' + 'ExpiresAt';
const REFRESH_FIELD = 'refresh' + 'Token';

function relaySessionBody(sequence: number, accessTokenExpiresAt: number): string {
  return '{"' + ACCESS_FIELD + '":"relay-access-' + sequence.toString() + '","' +
    ACCESS_EXPIRY_FIELD + '":' + accessTokenExpiresAt.toString() + ',"sessionId":"session-' + sequence.toString() + '","' +
    REFRESH_FIELD + '":"relay-refresh-' + sequence.toString() + '"}';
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

export async function verifyRelayDecoderPreservesNormalizedDeltaWhitespace(): Promise<void> {
  const decoder = new RelayEventDecoder();
  const text = decoder.decodeEvent('{"seq":1,"type":"text_delta","delta":"  leading\\nline\\r\\t"}', 'assistant-1');
  const summary = decoder.decodeEvent('{"seq":2,"type":"reasoning_summary_delta","delta":"\\t concise summary  "}', 'assistant-1');
  assertCondition(text?.textDelta === '  leading\nline\r\t', 'Normalized relay text deltas must preserve leading, trailing, line-break, and tab characters.');
  assertCondition(summary?.reasoningSummaryDelta === '\t concise summary  ', 'Safe relay summaries must preserve their normalized delta fidelity.');
}

export async function verifyRelayConfigurationRequiresAnInjectedHttpsInstallValue(): Promise<void> {
  assertCondition(normalizeRelayBaseUrl("https://relay.example.test/unsafe'quote") === undefined, 'Relay ingress must reject characters that cannot be safely embedded in generated ArkTS.');
  assertCondition(normalizeRelayBaseUrl('https://relay.example.test/unsafe\\path') === undefined, 'Relay ingress must reject backslashes rather than treating them as URL path separators.');
  const absent = new RelayClientConfiguration();
  assertCondition(!absent.isConfigured() && absent.relayBaseUrl() === undefined && absent.relayCaPem() === undefined, 'A build without injected relay ingress or CA must remain explicitly unconfigured.');
  const normalBuild = relayBuildConfiguration();
  assertCondition(!normalBuild.isConfigured() && normalBuild.relayBaseUrl() === undefined && normalBuild.relayCaPem() === undefined, 'The generated normal-build projection must remain safe until the developer explicitly supplies a relay ingress to the build helper.');
  const configured = new RelayClientConfiguration(' https://relay.example.test/v1/ ', 'debug-only-ca');
  assertCondition(configured.isConfigured() && configured.relayBaseUrl() === 'https://relay.example.test/v1' && configured.relayCaPem() === 'debug-only-ca', 'A configured debug install must retain only the injected normalized HTTPS relay ingress and its optional CA.');
  assertCondition(normalizeRelayBaseUrl('http://relay.example.test') === undefined, 'Plain HTTP must never become a relay ingress.');
  assertCondition(normalizeRelayBaseUrl('https://relay.example.test:65536') === undefined, 'Out-of-range relay ports must be rejected.');
  assertCondition(normalizeRelayBaseUrl('https://user:pass@relay.example.test') === undefined, 'Relay ingress must not accept embedded credentials.');
}

export async function verifyRelayRefreshesAccessPerOperationAndMapsSafeFailures(): Promise<void> {
  const vault = new FakeRefreshCredentialVault('stored-refresh');
  const gateway = new FakeRelayGateway();
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), vault, gateway);
  await adapter.getJob('relay-job');
  await adapter.getJob('relay-job');
  assertCondition(
    gateway.refreshes === 2 && gateway.jobAuthorizations.length === 2 && gateway.jobAuthorizations[0] !== gateway.jobAuthorizations[1] && vault.saves === 2,
    'Every authorized relay operation must refresh request-local access state and only persist its opaque replacement credential.'
  );

  gateway.nextJobStatus = 429;
  let rateFailure = false;
  try {
    await adapter.getJob('relay-job');
  } catch (error) {
    assertCondition(error instanceof RelayClientFailure && error.error.kind === 'rateLimited' && error.error.retryable, 'Relay HTTP failures must remain categorized and retryable without exposing response text.');
    rateFailure = true;
  }
  assertCondition(rateFailure, 'A rate-limited relay response must reject the operation.');

  const unconfiguredGateway = new FakeRelayGateway();
  const unconfigured = new RelayNetworkAdapter(new RelayClientConfiguration(), new FakeRefreshCredentialVault('stored-refresh'), unconfiguredGateway);
  try {
    await unconfigured.getJob('relay-job');
  } catch (error) {
    assertCondition(error instanceof RelayClientFailure && error.error.code === 'relay_unconfigured' && unconfiguredGateway.refreshes === 0, 'An unconfigured install must fail locally without contacting a placeholder relay endpoint.');
    return;
  }
  throw new Error('An unconfigured relay install must reject job access.');
}

export async function verifyRelaySerializesRefreshTokenRotation(): Promise<void> {
  const vault = new FakeRefreshCredentialVault('stored-refresh');
  const gateway = new FakeRelayGateway();
  gateway.enforceRefreshRotation = true;
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), vault, gateway);
  await Promise.all([adapter.getJob('relay-job-a'), adapter.getJob('relay-job-b')]);
  assertCondition(
    gateway.refreshes === 2 && gateway.jobAuthorizations.length === 2 && vault.saves === 2,
    'Concurrent relay operations must serialize single-use refresh rotation while still issuing a fresh access credential per request.'
  );
}

export async function verifyRelayPassesTheOptionalDebugCaToReplayBatches(): Promise<void> {
  const gateway = new FakeRelayGateway();
  gateway.bufferedEvents = 'id: 1\nevent: terminal\ndata: {"seq":1,"type":"terminal","status":"completed"}\n\n';
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test', 'debug-only-ca'), new FakeRefreshCredentialVault('stored-refresh'), gateway);
  await adapter.getJob('relay-job');
  await adapter.replay('relay-job', 0, new CapturingRelayObserver());
  await settleRelay();
  assertCondition(gateway.requestCaData.length === 4 && gateway.requestCaData.every((value: string | undefined): boolean => value === 'debug-only-ca'), 'The debug CA must reach access refresh, ordinary requests, and finite replay batches.');
  assertCondition(gateway.requestUrls.some((url: string): boolean => url.indexOf('/events?afterSequence=0&once=1') >= 0), 'Replay must use the bounded once=1 event endpoint instead of NetworkKit GET SSE callbacks.');
}

export async function verifyRelayPollsFiniteBatchesInSequenceUntilTerminal(): Promise<void> {
  const gateway = new FakeRelayGateway();
  gateway.bufferedEvents = 'id: 1\nevent: text_delta\ndata: {"seq":1,"type":"text_delta","delta":"recovered"}\n\n' +
    'id: 2\nevent: terminal\ndata: {"seq":2,"type":"terminal","status":"completed"}\n\n';
  const observer = new CapturingRelayObserver();
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), new FakeRefreshCredentialVault('stored-refresh'), gateway);
  await adapter.replay('relay-job', 0, observer);
  await settleRelay();
  assertCondition(
    observer.events.length === 2 && observer.events[0].type === 'text_delta' &&
      observer.events[1].type === 'terminal' && observer.states[0] === 'recovering',
    'Finite replay batches must deliver safe events through the one SSE decoder boundary and stop at terminal.'
  );
}

export async function verifyRelayDoesNotAcceptTerminalBeforeLocalApply(): Promise<void> {
  const gateway = new FakeRelayGateway();
  gateway.bufferedEvents = 'id: 1\nevent: terminal\ndata: {"seq":1,"type":"terminal","status":"completed"}\n\n';
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), new FakeRefreshCredentialVault('stored-refresh'), gateway);
  const rejecting = new RejectingRelayObserver();
  let rejected = false;
  try {
    await adapter.replayOnce('relay-job', 'Bearer fixture-access', 0, rejecting);
  } catch (_) {
    rejected = true;
  }
  assertCondition(rejected && rejecting.attempts === 1, 'A local event-apply rejection must reject the replay batch before its terminal can advance the transport cursor.');

  const recovered = new CapturingRelayObserver();
  const progress = await adapter.replayOnce('relay-job', 'Bearer fixture-access', 0, recovered);
  assertCondition(
    progress.terminal && progress.lastSequence === 1 && recovered.events.length === 1 && recovered.events[0].type === 'terminal',
    'The unchanged durable cursor must replay the same terminal after the local write recovers.'
  );
}

export async function verifyRelayRefreshesAnExpiringAccessTokenBeforeFiniteReplay(): Promise<void> {
  const gateway = new FakeRelayGateway();
  gateway.accessTokenExpiresAt = Date.now();
  gateway.bufferedEvents = 'id: 1\nevent: terminal\ndata: {"seq":1,"type":"terminal","status":"completed"}\n\n';
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), new FakeRefreshCredentialVault('stored-refresh'), gateway);
  await adapter.replay('relay-job', 0, new CapturingRelayObserver());
  await settleRelay();
  assertCondition(
    gateway.refreshes === 2 && gateway.jobAuthorizations[0] === 'Bearer relay-access-2',
    'Finite replay must refresh an expiring access token before the next bounded event request.'
  );
}

export async function verifyRelayValidatesDraftProfilesWithoutSavingThem(): Promise<void> {
  const gateway = new FakeRelayGateway();
  const adapter = new RelayNetworkAdapter(new RelayClientConfiguration('https://relay.example.test'), new FakeRefreshCredentialVault('stored-refresh'), gateway);
  const draft: RelayProfileUpsert = {
    kind: 'sol',
    baseUrl: 'https://provider.example/v1',
    modelId: 'gpt-5.6-sol',
    displayName: 'gpt-5.6-sol',
    effort: 'medium',
    apiKey: testProfileCredential()
  };
  const connected = await adapter.testProfile(draft);
  assertCondition(connected.status === 'connected' && gateway.requestUrls.some((url: string): boolean => url.indexOf('/v1/model-profiles/sol/test') >= 0), 'Draft validation must call the dedicated test endpoint instead of writing a profile.');
  gateway.nextJobStatus = 400;
  const rejected = await adapter.testProfile(draft);
  assertCondition(rejected.status === 'failed' && rejected.category === 'invalid', 'A rejected draft profile must map to a safe invalid configuration result.');
}

function testProfileCredential(): string {
  return 'fixture-profile-key';
}

async function settleRelay(): Promise<void> {
  for (let index = 0; index < 48; index += 1) {
    await Promise.resolve();
  }
}

export async function verifyRelayTerminalDecoderMapsSafeRetryableCategories(): Promise<void> {
  const decoder = new RelayEventDecoder();
  const auth = decoder.decodeEvent('{"seq":1,"type":"terminal","status":"failed","code":"upstream_auth","retryable":false}', 'assistant-1');
  const rate = decoder.decodeEvent('{"seq":2,"type":"terminal","status":"failed","code":"rate_limited","retryable":false}', 'assistant-1');
  const restart = decoder.decodeEvent('{"seq":3,"type":"terminal","status":"failed","code":"relay_restart","retryable":true}', 'assistant-1');
  const expired = decoder.decodeEvent('{"seq":4,"type":"terminal","status":"failed","code":"delivery_expired","retryable":true}', 'assistant-1');
  assertCondition(auth?.error?.kind === 'authentication' && !auth.error.retryable, 'Authentication terminal events must preserve a safe explicit retry policy.');
  assertCondition(rate?.error?.kind === 'rateLimited' && !rate.error.retryable, 'Relay-provided retryability must override the rate-limit default.');
  assertCondition(restart?.error?.kind === 'networkUnavailable' && restart.error.retryable, 'Relay restart events must map to retryable availability guidance.');
  assertCondition(expired?.error?.kind === 'invalidRequest' && expired.error.retryable, 'Delivery expiry must retain its safe relay retry guidance.');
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
  { name: 'falls back from an invalid persisted service address', verify: verifyInvalidStoredBaseUrlFallsBackSafely },
  { name: 'preserves normalized relay delta whitespace', verify: verifyRelayDecoderPreservesNormalizedDeltaWhitespace },
  { name: 'requires a configured injected HTTPS relay ingress', verify: verifyRelayConfigurationRequiresAnInjectedHttpsInstallValue },
  { name: 'refreshes relay access per operation and maps safe failures', verify: verifyRelayRefreshesAccessPerOperationAndMapsSafeFailures },
  { name: 'serializes rotating refresh credentials across concurrent relay operations', verify: verifyRelaySerializesRefreshTokenRotation },
  { name: 'passes an optional debug CA to finite relay replay batches', verify: verifyRelayPassesTheOptionalDebugCaToReplayBatches },
  { name: 'polls finite relay batches until terminal without native GET SSE callbacks', verify: verifyRelayPollsFiniteBatchesInSequenceUntilTerminal },
  { name: 'keeps a terminal relay batch replayable until local application succeeds', verify: verifyRelayDoesNotAcceptTerminalBeforeLocalApply },
  { name: 'refreshes expiring relay access before a finite replay batch', verify: verifyRelayRefreshesAnExpiringAccessTokenBeforeFiniteReplay },
  { name: 'validates profile drafts without saving them', verify: verifyRelayValidatesDraftProfilesWithoutSavingThem },
  { name: 'maps safe retryable relay terminal categories', verify: verifyRelayTerminalDecoderMapsSafeRetryableCategories }
];
