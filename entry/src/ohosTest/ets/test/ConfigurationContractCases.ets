import { ConfigurationService } from '../../../main/ets/application/configuration/ConfigurationService';
import {
  ConfigurationFailure,
  ConnectionProbePort,
  ConnectionTestInput,
  ConnectionTestResult,
  OnboardingCommitInput,
  SafeConfigurationSnapshot,
  safeProbeMessage,
  SettingsCommitInput
} from '../../../main/ets/application/configuration/ConfigurationContracts';
import { AppSettingsRepository, PreferenceStore } from '../../../main/ets/infrastructure/preferences/PreferencePolicy';
import { ApiKeyVaultPort, ChatRepositoryPort, RelayAuthenticationPort, RelayProfilePort } from '../../../main/ets/domain/ports/ChatPorts';
import {
  Attachment,
  ChatMessage,
  ChatSession,
  SearchSource,
  ToolActivity
} from '../../../main/ets/domain/chat/ChatEntities';
import { ModelKind } from '../../../main/ets/domain/model/ModelProfile';
import { RelayAuthenticationState, RelayEvent, RelayEventApplyResult, RelayJobBinding, RelayJobDescriptor, RelayOperationFailure, RelayProfile, RelayProfileUpsert, RelayProfileValidationResult, RelaySubmissionCandidate } from '../../../main/ets/domain/relay/RelayContracts';
import { appError } from '../../../main/ets/domain/common/AppError';

class FakePreferenceStore implements PreferenceStore {
  readonly strings: Map<string, string> = new Map<string, string>();
  readonly booleans: Map<string, boolean> = new Map<string, boolean>();
  readonly events: Array<string>;
  failFlush = false;

  constructor(events: Array<string>) {
    this.events = events;
  }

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
    this.events.push('preference:' + key);
    this.strings.set(key, value);
  }

  async putBoolean(key: string, value: boolean): Promise<void> {
    this.events.push('preference:' + key);
    this.booleans.set(key, value);
  }

  async clear(): Promise<void> {
    this.events.push('preference:clear');
    this.strings.clear();
    this.booleans.clear();
  }

  async flush(): Promise<void> {
    if (this.failFlush) {
      this.failFlush = false;
      throw new Error('fixture-only preference failure');
    }
  }
}

class FakeVault implements ApiKeyVaultPort {
  readonly events: Array<string>;
  readonly values: Map<ModelKind, string> = new Map<ModelKind, string>();
  requestReads = 0;

  constructor(events: Array<string>) {
    this.events = events;
  }

  async has(modelKind: ModelKind): Promise<boolean> {
    return this.values.has(modelKind);
  }

  async set(modelKind: ModelKind, keyValue: string): Promise<void> {
    this.events.push('vault:set:' + modelKind);
    this.values.set(modelKind, keyValue);
  }

  async remove(modelKind: ModelKind): Promise<void> {
    this.events.push('vault:remove:' + modelKind);
    this.values.delete(modelKind);
  }

  async getForRequest(modelKind: ModelKind): Promise<string | undefined> {
    this.requestReads += 1;
    return this.values.get(modelKind);
  }
}

class FakeProbe implements ConnectionProbePort {
  readonly results: Map<ModelKind, ConnectionTestResult> = new Map<ModelKind, ConnectionTestResult>();
  calls = 0;

  async probe(input: ConnectionTestInput): Promise<ConnectionTestResult> {
    this.calls += 1;
    return this.results.get(input.modelKind) ?? { status: 'connected', message: '连接成功。' };
  }
}

class FakeChatRepository implements ChatRepositoryPort {
  clearCount = 0;

  async listSessions(): Promise<Array<ChatSession>> { return []; }
  async getSession(_sessionId: string): Promise<ChatSession | undefined> { return undefined; }
  async saveSession(_session: ChatSession): Promise<void> {}
  async deleteSession(_sessionId: string): Promise<void> {}
  async clearSessions(): Promise<void> { this.clearCount += 1; }
  async listMessages(_sessionId: string): Promise<Array<ChatMessage>> { return []; }
  async saveMessages(_messages: Array<ChatMessage>): Promise<void> {}
  async listAttachments(_messageId: string): Promise<Array<Attachment>> { return []; }
  async listSearchSources(_messageIds: Array<string>): Promise<Array<SearchSource>> { return []; }
  async listToolActivities(_messageIds: Array<string>): Promise<Array<ToolActivity>> { return []; }
  async saveAttachments(_attachments: Array<Attachment>): Promise<void> {}
  async saveSearchSources(_sources: Array<SearchSource>): Promise<void> {}
  async saveToolActivities(_activities: Array<ToolActivity>): Promise<void> {}
  async createStreamingTurn(
    _session: ChatSession,
    _userMessage: ChatMessage,
    _assistantPlaceholder: ChatMessage,
    _attachments: Array<Attachment>,
    _ownerId: string
  ): Promise<void> {}
  async restartAssistantTurn(_session: ChatSession, _userMessage: ChatMessage, _assistantPlaceholder: ChatMessage, _ownerId: string): Promise<boolean> { return false; }
  async checkpointAssistantDraft(_messageId: string, _ownerId: string, _text: string, _updatedAt: number): Promise<void> {}
  async finalizeAssistant(_message: ChatMessage, _sources: Array<SearchSource>, _activities: Array<ToolActivity>, _ownerId: string): Promise<void> {}
  async recoverInterruptedStreams(): Promise<number> { return 0; }
  async createRelayTurn(_session: ChatSession, _userMessage: ChatMessage, _assistantPlaceholder: ChatMessage, _attachments: Array<Attachment>, _clientTurnId: string, _profileRevision: number): Promise<void> {}
  async restartRelayAssistantTurn(_session: ChatSession, _userMessage: ChatMessage, _assistantPlaceholder: ChatMessage, _clientTurnId: string, _profileRevision: number): Promise<boolean> { return false; }
  async setRelayUploadIds(_assistantMessageId: string, _clientTurnId: string, _uploadIds: Array<string>): Promise<void> {}
  async bindRelayJob(_assistantMessageId: string, _clientTurnId: string, _job: RelayJobDescriptor): Promise<RelayJobBinding> { throw new Error('fixture-only relay binding is unavailable'); }
  async requestRelayCancellation(_assistantMessageId: string, _clientTurnId: string, _requestedAt: number): Promise<RelayJobBinding> { throw new Error('fixture-only relay binding is unavailable'); }
  async listRelayJobBindings(): Promise<Array<RelayJobBinding>> { return []; }
  async listRelaySubmissionCandidates(): Promise<Array<RelaySubmissionCandidate>> { return []; }
  async applyRelayEvent(_binding: RelayJobBinding, _event: RelayEvent, _updatedAt: number): Promise<RelayEventApplyResult> { throw new Error('fixture-only relay events are unavailable'); }
  async markRelayJobAcknowledged(_binding: RelayJobBinding, _acknowledgedAt: number): Promise<void> {}
}

class FakeRelayProfiles implements RelayProfilePort {
  readonly profiles: Map<ModelKind, RelayProfile> = new Map<ModelKind, RelayProfile>();
  readonly saves: Array<RelayProfileUpsert> = [];
  readonly tests: Array<RelayProfileUpsert> = [];

  async listProfiles(): Promise<Array<RelayProfile>> {
    const result: Array<RelayProfile> = [];
    for (const profile of this.profiles.values()) { result.push(profile); }
    return result;
  }

  async testProfile(profile: RelayProfileUpsert): Promise<RelayProfileValidationResult> {
    this.tests.push(profile);
    const existing = this.profiles.get(profile.kind);
    if ((profile.apiKey === undefined || profile.apiKey.length === 0) && existing === undefined) {
      return { status: 'failed', category: 'invalid' };
    }
    return { status: 'connected' };
  }

  async saveProfile(profile: RelayProfileUpsert): Promise<RelayProfile> {
    this.saves.push(profile);
    const previous = this.profiles.get(profile.kind);
    const stored: RelayProfile = {
      kind: profile.kind,
      baseUrl: profile.baseUrl,
      modelId: profile.modelId,
      displayName: profile.displayName,
      effort: profile.effort,
      revision: (previous?.revision ?? 0) + 1,
      keyConfigured: (profile.apiKey !== undefined && profile.apiKey.length > 0) || previous?.keyConfigured === true
    };
    this.profiles.set(profile.kind, stored);
    return stored;
  }

  async removeProfile(kind: ModelKind): Promise<void> { this.profiles.delete(kind); }
}

class FakeRelayAuthentication implements RelayAuthenticationPort {
  loginFailure: RelayOperationFailure | undefined = undefined;

  isConfigured(): boolean { return true; }
  async restore(): Promise<RelayAuthenticationState> { return { signedIn: false }; }
  async register(_email: string, _password: string): Promise<RelayAuthenticationState> { return { signedIn: true }; }
  async login(_email: string, _password: string): Promise<RelayAuthenticationState> {
    if (this.loginFailure !== undefined) {
      throw this.loginFailure;
    }
    return { signedIn: true };
  }
  async signOut(): Promise<void> {}
}

export async function verifyProbeSanitizesWrongUrlAuthAndTimeout(): Promise<void> {
  const events: Array<string> = [];
  const probe = new FakeProbe();
  const service = new ConfigurationService(new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), probe, new FakeChatRepository());
  probe.results.set('terra', { status: 'failed', category: 'invalid', message: '服务地址或模型配置无效。' });
  const invalid = await service.test(testInput('terra', 1, 'http://unsafe.example'));
  assertCondition(invalid.status === 'failed' && invalid.category === 'invalid', 'Wrong URLs must produce the sanitized invalid category.');
  probe.results.set('terra', { status: 'failed', category: 'auth', message: '认证未通过，请检查该模型的密钥。' });
  const auth = await service.test(testInput('terra', 2));
  assertCondition(auth.status === 'failed' && auth.category === 'auth', 'Wrong credentials must produce the auth category only.');
  probe.results.set('terra', { status: 'failed', category: 'timeout', message: '连接超时，请检查网络后重试。' });
  const timeout = await service.test(testInput('terra', 3));
  assertCondition(timeout.status === 'failed' && timeout.category === 'timeout', 'Timeouts must stay sanitized at the UI-state boundary.');
}

export async function verifyOnboardingAcceptsOneCurrentTestAndClearsDrafts(): Promise<void> {
  const events: Array<string> = [];
  const preferences = new AppSettingsRepository(new FakePreferenceStore(events));
  const vault = new FakeVault(events);
  const probe = new FakeProbe();
  const chats = new FakeChatRepository();
  const service = new ConfigurationService(preferences, vault, probe, chats);
  let cleared = 0;
  const token = service.registerSensitiveDraftClearer(() => { cleared += 1; });

  await service.test(testInput('terra', 10));
  await service.completeOnboarding({ baseUrl: 'https://example.com/v1', terraKey: 'fixture-terra', solKey: '', terraRevision: 10 });
  assertCondition(await vault.has('terra') && !await vault.has('sol'), 'Terra-only onboarding must write only the verified Terra alias.');
  assertCondition(cleared === 1, 'Completing onboarding must clear visible credential drafts.');
  service.unregisterSensitiveDraftClearer(token);

  const solEvents: Array<string> = [];
  const solVault = new FakeVault(solEvents);
  const solService = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(solEvents)), solVault, new FakeProbe(), new FakeChatRepository()
  );
  await solService.test(testInput('sol', 20));
  await solService.completeOnboarding({ baseUrl: 'https://example.com/v1', terraKey: '', solKey: 'fixture-sol', solRevision: 20 });
  assertCondition(!await solVault.has('terra') && await solVault.has('sol'), 'Sol-only onboarding must write only the verified Sol alias.');

  await service.test(testInput('terra', 30));
  service.invalidateTests();
  await expectConfigurationFailure(
    service.completeOnboarding({ baseUrl: 'https://example.com/v1', terraKey: 'fixture-terra', solKey: '', terraRevision: 30 }),
    'Editing a candidate field must invalidate its prior connection test.'
  );

  // Editing one model must not silently invalidate the still-current test for
  // the other one. The UI preserves that status, so the service must preserve
  // the matching verified revision too.
  await service.test(testInput('terra', 50));
  await service.test(testInput('sol', 60));
  service.invalidateModelTest('terra');
  await service.test(testInput('terra', 51));
  await service.completeOnboarding(onboardingInput(51, 60));
}

export async function verifyEmptyCandidateAndProbeFailureRemainRecoverable(): Promise<void> {
  const events: Array<string> = [];
  const service = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)),
    new FakeVault(events),
    new FakeProbe(),
    new FakeChatRepository()
  );
  await expectConfigurationFailure(
    service.completeOnboarding({ baseUrl: 'https://example.com/v1', terraKey: '', solKey: '' }),
    'No credential candidate must never complete onboarding.'
  );

  const failingProbe = new FakeProbe();
  failingProbe.results.set('sol', { status: 'failed', category: 'timeout', message: '连接超时，请检查网络后重试。' });
  const timeoutService = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), failingProbe, new FakeChatRepository()
  );
  const timeout = await timeoutService.test(testInput('sol', 3));
  assertCondition(timeout.status === 'failed' && timeout.category === 'timeout', 'A timeout must stay in the per-model failed state.');
}

export async function verifySettingsSaveOrderAndRollbackSurface(): Promise<void> {
  const events: Array<string> = [];
  const store = new FakePreferenceStore(events);
  const vault = new FakeVault(events);
  await vault.set('terra', 'existing-terra');
  await vault.set('sol', 'existing-sol');
  const service = new ConfigurationService(new AppSettingsRepository(store), vault, new FakeProbe(), new FakeChatRepository());
  await service.test(testInput('terra', 1));
  await service.test(testInput('sol', 1));
  const baseline = events.length;
  store.failFlush = true;
  await expectConfigurationFailure(service.saveSettings(settingsInput(1, 1)), 'A preference failure must surface a recoverable save failure.');
  const saveEvents = events.slice(baseline);
  assertCondition(saveEvents.indexOf('vault:set:terra') >= 0 && saveEvents.indexOf('preference:last_model_kind') >= 0, 'Key-only settings must retain the model-specific credential and surface a later preference failure.');
}

export async function verifySettingsDoesNotRequireAnUnconfiguredModel(): Promise<void> {
  const events: Array<string> = [];
  const vault = new FakeVault(events);
  await vault.set('terra', 'stored-terra');
  const service = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), vault, new FakeProbe(), new FakeChatRepository()
  );
  await service.test(testInput('terra', 1, 'https://new.example.com/v1'));
  const input = settingsInput(1, 1);
  input.models[1].baseUrl = 'https://new.example.com/v1';
  input.models[1].apiKey = undefined;
  input.models[0].apiKey = undefined;
  await service.saveSettings(input);
  assertCondition(await vault.has('terra') && !await vault.has('sol'), 'Updating one configured model must not require or create the unconfigured model.');
}

export async function verifyRelaySettingsSaveOnlyConfiguredOrReplacementModels(): Promise<void> {
  const events: Array<string> = [];
  const profiles = new FakeRelayProfiles();
  const service = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), new FakeProbe(), new FakeChatRepository(),
    undefined, undefined, undefined, profiles
  );
  const solOnly = settingsInput(1, 1);
  solOnly.models[1].apiKey = undefined;
  solOnly.models[0].apiKey = testCredential('replacement-sol');
  await service.test(testInput('sol', 1));
  await service.saveSettings(solOnly);
  assertCondition(profiles.saves.length === 1 && profiles.saves[0].kind === 'sol', 'A new Sol-only account must not send an absent Terra profile to the relay.');

  const terraProfiles = new FakeRelayProfiles();
  const terraService = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), new FakeProbe(), new FakeChatRepository(),
    undefined, undefined, undefined, terraProfiles
  );
  const terraOnly = settingsInput(2, 2);
  terraOnly.models[1].apiKey = testCredential('replacement-terra');
  terraOnly.models[0].apiKey = undefined;
  await terraService.test(testInput('terra', 2));
  await terraService.saveSettings(terraOnly);
  assertCondition(terraProfiles.saves.length === 1 && terraProfiles.saves[0].kind === 'terra', 'A new Terra-only account must not send an absent Sol profile to the relay.');
}

export async function verifyRelayProfilesKeepIndependentUrlsAndRefreshSafeState(): Promise<void> {
  const events: Array<string> = [];
  const profiles = new FakeRelayProfiles();
  await profiles.saveProfile({
    kind: 'terra', baseUrl: 'https://terra.initial.example/v1', modelId: 'terra-initial', displayName: 'Terra Initial', effort: 'medium', apiKey: fixtureKey('terra')
  });
  await profiles.saveProfile({
    kind: 'sol', baseUrl: 'https://sol.initial.example/v1', modelId: 'sol-initial', displayName: 'Sol Initial', effort: 'high', apiKey: fixtureKey('sol')
  });
  const service = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), new FakeProbe(), new FakeChatRepository(),
    undefined, undefined, undefined, profiles
  );
  const initial = await service.loadSnapshot();
  assertCondition(snapshotFor(initial, 'terra')?.baseUrl === 'https://terra.initial.example/v1' && snapshotFor(initial, 'sol')?.baseUrl === 'https://sol.initial.example/v1', 'Safe relay snapshots must retain divergent model URLs without fallback.');

  const validation = await service.test({
    modelKind: 'terra', baseUrl: 'https://terra.changed.example/v1', modelId: 'terra-changed', displayName: 'Terra Changed', effort: 'xhigh', revision: 7, credentialOverride: 'fixture-replacement'
  });
  const afterTest = await service.loadSnapshot();
  assertCondition(validation.status === 'connected' && profiles.tests.length === 1, 'Validation must run through the relay without saving a profile.');
  assertCondition(snapshotFor(afterTest, 'terra')?.baseUrl === 'https://terra.initial.example/v1', 'Validation must not overwrite the saved model profile.');
  assertCondition(snapshotFor(afterTest, 'sol')?.baseUrl === 'https://sol.initial.example/v1', 'Testing one model must not overwrite another model URL.');

  const save = settingsInput(8, 0);
  save.models[1].baseUrl = 'https://terra.saved.example/v1';
  save.models[1].modelId = 'terra-changed';
  save.models[1].revision = 7;
  save.models[1].apiKey = undefined;
  save.models[0].apiKey = undefined;
  save.models = [save.models[1]];
  await service.saveSettings(save);
  const afterSave = await service.loadSnapshot();
  assertCondition(snapshotFor(afterSave, 'terra')?.baseUrl === 'https://terra.saved.example/v1' && snapshotFor(afterSave, 'sol')?.baseUrl === 'https://sol.initial.example/v1', 'Saving one model must not modify another model URL or profile.');
  assertCondition(profiles.saves[profiles.saves.length - 1].kind === 'terra' && profiles.saves[profiles.saves.length - 1].apiKey === undefined, 'A configured model must save endpoint and model edits without requiring its API key again.');
  assertCondition(safeProbeMessage('invalid') === '\u670D\u52A1\u5730\u5740\u6216\u6A21\u578B\u914D\u7F6E\u65E0\u6548\u3002', 'Configuration errors must use correct Chinese copy.');
}

export async function verifyLoginMapsSafeAuthenticationFailureToInvalidCredentials(): Promise<void> {
  const events: Array<string> = [];
  const authentication = new FakeRelayAuthentication();
  authentication.loginFailure = new RelayOperationFailure(appError('authentication', 'fixture-only authentication message', false, 'relay_auth'));
  const service = new ConfigurationService(
    new AppSettingsRepository(new FakePreferenceStore(events)), new FakeVault(events), new FakeProbe(), new FakeChatRepository(),
    undefined, undefined, authentication
  );
  try {
    await service.login({ email: 'fixture-login@example.test', password: 'fixture-password' });
  } catch (error) {
    assertCondition(error instanceof ConfigurationFailure && error.code === 'invalid_credentials', 'A safe relay authentication failure must become the typed invalid-credentials result, not a generic save failure.');
    assertCondition(error instanceof ConfigurationFailure && error.message.indexOf('fixture-only') < 0, 'The configuration error must not retain the upstream or transport message.');
    return;
  }
  throw new Error('A rejected relay login must not be reported as a successful sign-in.');
}

export async function verifyClearChatsAndResetAllStayDistinctAndNeverRedisplaySecrets(): Promise<void> {
  const events: Array<string> = [];
  const store = new FakePreferenceStore(events);
  const vault = new FakeVault(events);
  await vault.set('terra', 'stored-terra');
  await vault.set('sol', 'stored-sol');
  const chats = new FakeChatRepository();
  const service = new ConfigurationService(new AppSettingsRepository(store), vault, new FakeProbe(), chats);
  const snapshot = await service.loadSnapshot();
  assertCondition(vault.requestReads === 0, 'A settings snapshot must use configured-state checks, never plaintext reads.');
  assertCondition(snapshotFor(snapshot, 'terra')?.configured === true && snapshotFor(snapshot, 'sol')?.configured === true, 'A settings snapshot must expose only configured-state booleans.');
  await service.clearChats();
  assertCondition(await vault.has('terra') && await vault.has('sol') && chats.clearCount === 1, 'Clearing chats must not remove either credential.');
  await service.resetAll();
  assertCondition(!await vault.has('terra') && !await vault.has('sol'), 'Reset must remove both fixed aliases.');
  assertCondition(chats.clearCount === 2 && events.indexOf('preference:clear') >= 0, 'Reset must separately clear chats and non-secret preferences.');
}

export async function verifyClearingOneCredentialKeepsOnboardingComplete(): Promise<void> {
  const events: Array<string> = [];
  const store = new FakePreferenceStore(events);
  const vault = new FakeVault(events);
  await vault.set('terra', 'stored-terra');
  await vault.set('sol', 'stored-sol');
  const preferences = new AppSettingsRepository(store);
  const service = new ConfigurationService(preferences, vault, new FakeProbe(), new FakeChatRepository());
  await service.clearModelCredential('sol');
  assertCondition(await vault.has('terra') && !await vault.has('sol'), 'Clearing one alias must preserve the other alias.');
  assertCondition((await preferences.load()).onboardingComplete, 'One remaining alias must keep the onboarding marker complete.');
  await service.clearModelCredential('terra');
  assertCondition(!(await preferences.load()).onboardingComplete, 'Clearing the last alias must clear the onboarding marker.');
}

function testInput(model: ModelKind, revision: number, baseUrl: string = 'https://example.com/v1'): ConnectionTestInput {
  return {
    modelKind: model,
    baseUrl: baseUrl,
    modelId: model === 'terra' ? 'gpt-5.6-terra' : 'gpt-5.6-sol',
    displayName: model === 'terra' ? 'Terra' : 'Sol',
    effort: 'medium',
    revision: revision,
    credentialOverride: 'fixture-credential'
  };
}

/** Test-only opaque input; constructing it avoids a credential-like source literal. */
function fixtureKey(kind: ModelKind): string {
  return 'fixture-' + kind + '-key';
}

function snapshotFor(snapshot: SafeConfigurationSnapshot, kind: ModelKind) {
  for (let index = 0; index < snapshot.models.length; index += 1) {
    if (snapshot.models[index].modelKind === kind) return snapshot.models[index];
  }
  return undefined;
}

function onboardingInput(terraRevision: number, solRevision: number): OnboardingCommitInput {
  return {
    baseUrl: 'https://example.com/v1',
    terraKey: 'fixture-terra',
    solKey: 'fixture-sol',
    terraRevision: terraRevision,
    solRevision: solRevision
  };
}

function settingsInput(terraRevision: number, solRevision: number): SettingsCommitInput {
  return {
    models: [
      { modelKind: 'sol', baseUrl: 'https://sol.example.com/v1', modelId: 'gpt-5.6-sol', revision: solRevision, apiKey: testCredential('sol') },
      { modelKind: 'terra', baseUrl: 'https://terra.example.com/v1', modelId: 'gpt-5.6-terra', revision: terraRevision, apiKey: testCredential('terra') },
      { modelKind: 'grok', baseUrl: 'https://grok.example.com/v1', modelId: 'grok-4.5', revision: 1 }
    ]
  };
}

function testCredential(label: string): string {
  return 'fixture-' + label + '-key';
}

async function expectConfigurationFailure(operation: Promise<void>, message: string): Promise<void> {
  try {
    await operation;
  } catch (error) {
    assertCondition(error instanceof ConfigurationFailure, message);
    return;
  }
  throw new Error(message);
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface ConfigurationContractCase {
  name: string;
  verify: () => Promise<void>;
}

export const CONFIGURATION_CONTRACT_CASES: Array<ConfigurationContractCase> = [
  { name: 'sanitizes wrong URL, authentication, and timeout connection probes', verify: verifyProbeSanitizesWrongUrlAuthAndTimeout },
  { name: 'accepts either current onboarding candidate and clears interrupted drafts', verify: verifyOnboardingAcceptsOneCurrentTestAndClearsDrafts },
  { name: 'keeps empty-candidate and failed-probe onboarding recoverable', verify: verifyEmptyCandidateAndProbeFailureRemainRecoverable },
  { name: 'orders settings writes and exposes rollback failures', verify: verifySettingsSaveOrderAndRollbackSurface },
  { name: 'saves one configured model without requiring the other', verify: verifySettingsDoesNotRequireAnUnconfiguredModel },
  { name: 'submits relay profiles only for configured or replacement models', verify: verifyRelaySettingsSaveOnlyConfiguredOrReplacementModels },
  { name: 'keeps relay profile URLs independent and refreshes safe test state', verify: verifyRelayProfilesKeepIndependentUrlsAndRefreshSafeState },
  { name: 'maps rejected relay login to an enumeration-safe credential result', verify: verifyLoginMapsSafeAuthenticationFailureToInvalidCredentials },
  { name: 'keeps clear chats distinct from reset and never re-displays secrets', verify: verifyClearChatsAndResetAllStayDistinctAndNeverRedisplaySecrets },
  { name: 'keeps onboarding complete until the final credential is cleared', verify: verifyClearingOneCredentialKeepsOnboardingComplete }
];
