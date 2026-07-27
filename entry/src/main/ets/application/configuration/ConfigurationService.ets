import { ChatRepositoryPort, ApiKeyVaultPort, ChatRuntimeLifecyclePort, RelayAuthenticationPort, RelayProfilePort } from '../../domain/ports/ChatPorts';
import { DEFAULT_MODEL_CATALOG, ModelKind } from '../../domain/model/ModelProfile';
import { AppSettingsRepository } from '../../infrastructure/preferences/PreferencePolicy';
import {
  ConfigurationFailure,
  ConnectionProbePort,
  ConnectionTestInput,
  ConnectionTestResult,
  OnboardingCommitInput,
  RelayAuthenticationOutcome,
  RelayLoginInput,
  RelayRegistrationInput,
  SafeModelConfiguration,
  SafeConfigurationSnapshot,
  safeProbeMessage,
  SettingsCommitInput
} from './ConfigurationContracts';
import { ConfigurationPageService } from './ApplicationRuntime';
import { UsageStatisticsPort } from '../usage/UsageStatistics';
import { TokenUsageSummary, emptyTokenUsageSummary } from '../../domain/usage/TokenUsagePolicy';
import { RelayOperationFailure, RelayProfile } from '../../domain/relay/RelayContracts';

type VerifiedRevision = Map<ModelKind, number>;

interface ModelSettingsDraft {
  baseUrl: string;
  modelId: string;
  revision: number;
  apiKey?: string;
}

/**
 * Coordinates the only Phase-E credential write path. Tests are remembered as
 * revision numbers, not as credentials, so key text cannot survive in service
 * state after a request returns.
 */
export class ConfigurationService implements ConfigurationPageService {
  private readonly preferences: AppSettingsRepository;
  private readonly vault: ApiKeyVaultPort;
  private readonly probe: ConnectionProbePort;
  private readonly chats: ChatRepositoryPort;
  private readonly chatRuntime: ChatRuntimeLifecyclePort | undefined;
  private readonly usageStatistics: UsageStatisticsPort | undefined;
  private readonly relayAuthentication: RelayAuthenticationPort | undefined;
  private readonly relayProfiles: RelayProfilePort | undefined;
  private verified: VerifiedRevision = new Map<ModelKind, number>();
  private readonly sensitiveClearers: Map<number, () => void> = new Map<number, () => void>();
  private nextClearerToken = 1;

  constructor(
    preferences: AppSettingsRepository,
    vault: ApiKeyVaultPort,
    probe: ConnectionProbePort,
    chats: ChatRepositoryPort,
    chatRuntime?: ChatRuntimeLifecyclePort,
    usageStatistics?: UsageStatisticsPort,
    relayAuthentication?: RelayAuthenticationPort,
    relayProfiles?: RelayProfilePort
  ) {
    this.preferences = preferences;
    this.vault = vault;
    this.probe = probe;
    this.chats = chats;
    this.chatRuntime = chatRuntime;
    this.usageStatistics = usageStatistics;
    this.relayAuthentication = relayAuthentication;
    this.relayProfiles = relayProfiles;
  }

  async loadSnapshot(): Promise<SafeConfigurationSnapshot> {
    if (this.relayProfiles !== undefined) {
      const profiles = await this.relayProfiles.listProfiles();
      return { models: safeModelsFromRelay(profiles) };
    }
    return { models: await safeModelsFromVault(this.vault) };
  }

  async loadUsageSummary(): Promise<TokenUsageSummary> {
    // Keeping this optional protects the configuration recovery route if a
    // future storage migration has not supplied the reporting adapter yet.
    return this.usageStatistics === undefined ? emptyTokenUsageSummary() : await this.usageStatistics.loadSummary();
  }

  async test(input: ConnectionTestInput): Promise<ConnectionTestResult> {
    if (this.relayProfiles !== undefined) {
      const result = await this.relayProfiles.testProfile({
        kind: input.modelKind,
        baseUrl: input.baseUrl,
        modelId: input.modelId,
        displayName: input.displayName,
        effort: input.effort,
        apiKey: input.credentialOverride
      });
      if (result.status === 'connected') {
        this.verified.set(input.modelKind, input.revision);
        return { status: 'connected', message: '\u8FDE\u63A5\u6210\u529F\u3002' };
      }
      this.invalidateModel(input.modelKind);
      const category = result.category ?? 'unavailable';
      return { status: 'failed', category: category, message: safeProbeMessage(category) };
    }
    let result: ConnectionTestResult;
    try {
      result = await this.probe.probe(input);
    } catch (_) {
      result = { status: 'failed', category: 'unavailable', message: '\u670D\u52A1\u6682\u4E0D\u53EF\u7528\uFF0C\u8BF7\u7A0D\u540E\u91CD\u8BD5\u3002' };
    }
    if (result.status === 'connected') {
      this.verified.set(input.modelKind, input.revision);
    } else {
      this.invalidateModel(input.modelKind);
    }
    return result;
  }

  invalidateTests(): void {
    this.verified.clear();
  }

  invalidateModelTest(model: ModelKind): void {
    this.invalidateModel(model);
  }

  async completeOnboarding(input: OnboardingCommitInput): Promise<void> {
    if (this.relayAuthentication !== undefined) {
      // The old local-key onboarding shape is deliberately not migrated or
      // uploaded. Pages must use register() then relay profile save.
      throw new ConfigurationFailure('invalid_draft');
    }
    const terraCandidate = hasText(input.terraKey);
    const solCandidate = hasText(input.solKey);
    if (!terraCandidate && !solCandidate) {
      throw new ConfigurationFailure('invalid_draft');
    }
    if (terraCandidate) {
      this.requireVerified('terra', input.terraRevision);
    }
    if (solCandidate) {
      this.requireVerified('sol', input.solRevision);
    }
    const defaultModel: ModelKind = terraCandidate ? 'terra' : 'sol';
    try {
      // The onboarding marker is deliberately the final preference write. If a
      // preceding secure-store or metadata write fails, the next boot remains
      // in onboarding because the marker and/or an alias is absent.
      if (terraCandidate) {
        await this.vault.set('terra', input.terraKey!);
      }
      if (solCandidate) {
        await this.vault.set('sol', input.solKey!);
      }
      await this.preferences.saveBaseUrl(input.baseUrl);
      await this.preferences.saveLastModel(defaultModel);
      await this.preferences.saveEffort('terra', 'medium');
      await this.preferences.saveEffort('sol', 'medium');
      await this.preferences.saveOnboardingComplete(true);
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.refreshConfiguration();
      }
      this.clearSensitiveDrafts();
      this.invalidateTests();
    } catch (error) {
      if (error instanceof ConfigurationFailure) {
        throw error;
      }
      // The UI keeps its in-memory draft so a user can retry. Asset Store and
      // Preferences cannot share a transaction, so this is an explicit and
      // recoverable rollback surface rather than a false "saved" result.
      throw new ConfigurationFailure('save_failed');
    }
  }

  async saveSettings(input: SettingsCommitInput): Promise<void> {
    if (this.relayProfiles !== undefined) {
      try {
        const currentProfiles = await this.relayProfiles.listProfiles();
        let selected: ModelKind | undefined = undefined;
        for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
          const definition = DEFAULT_MODEL_CATALOG[index];
          const draft = settingsFor(input, definition.kind);
          if (draft === undefined) {
            continue;
          }
          const credential = draft?.apiKey;
          const existing = profileFor(currentProfiles, definition.kind);
          if (!hasText(credential) && existing?.keyConfigured !== true) {
            continue;
          }
          this.requireVerified(definition.kind, draft.revision);
          await this.relayProfiles.saveProfile({
            kind: definition.kind,
            baseUrl: draft!.baseUrl,
            modelId: draft!.modelId,
            displayName: draft!.modelId,
            effort: 'medium',
            apiKey: credential
          });
          if (selected === undefined) {
            selected = definition.kind;
          }
        }
        if (selected === undefined) {
          for (let index = 0; index < currentProfiles.length; index += 1) {
            if (currentProfiles[index].keyConfigured) {
              selected = currentProfiles[index].kind;
              break;
            }
          }
        }
        if (selected === undefined) {
          throw new ConfigurationFailure('invalid_draft');
        }
        await this.preferences.saveLastModel(selected);
        if (this.chatRuntime !== undefined) { await this.chatRuntime.refreshConfiguration(); }
        this.invalidateTests();
        return;
      } catch (error) {
        if (error instanceof ConfigurationFailure) {
          throw error;
        }
        throw new ConfigurationFailure('save_failed');
      }
    }
    try {
      let selected: ModelKind | undefined = undefined;
      for (let index = 0; index < input.models.length; index += 1) {
        const model = input.models[index];
        if (hasText(model.apiKey)) {
          this.requireVerified(model.modelKind, model.revision);
          await this.vault.set(model.modelKind, model.apiKey!);
          if (selected === undefined) {
            selected = model.modelKind;
          }
        }
      }
      if (selected !== undefined) await this.preferences.saveLastModel(selected);
      await this.preferences.saveOnboardingComplete(await this.hasAnyCredential());
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.refreshConfiguration();
      }
      this.invalidateTests();
    } catch (error) {
      if (error instanceof ConfigurationFailure) {
        throw error;
      }
      throw new ConfigurationFailure('save_failed');
    }
  }

  async clearModelCredential(model: ModelKind): Promise<void> {
    if (this.relayProfiles !== undefined) {
      try {
        await this.relayProfiles.removeProfile(model);
        if (this.chatRuntime !== undefined) { await this.chatRuntime.refreshConfiguration(); }
        this.invalidateTests();
        return;
      } catch (_) {
        throw new ConfigurationFailure('save_failed');
      }
    }
    try {
      await this.vault.remove(model);
      await this.preferences.saveOnboardingComplete(await this.hasAnyCredential());
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.refreshConfiguration();
      }
      this.invalidateTests();
    } catch (_) {
      throw new ConfigurationFailure('save_failed');
    }
  }

  async clearChats(): Promise<void> {
    try {
      // This intentionally does not access the vault or preferences.
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.clearAllChats();
      } else {
        await this.chats.clearSessions();
      }
    } catch (_) {
      throw new ConfigurationFailure('save_failed');
    }
  }

  async resetAll(): Promise<void> {
    try {
      // Remove secure data and non-secret settings separately; both operations
      // are idempotent, and a partial failure still causes the boot gate to
      // return to onboarding because at least one required condition is false.
      if (this.relayAuthentication !== undefined) {
        await this.relayAuthentication.signOut();
      } else {
        await this.vault.remove('terra');
        await this.vault.remove('sol');
        await this.vault.remove('grok');
      }
      await this.preferences.clearAll();
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.clearAllChats();
      } else {
        await this.chats.clearSessions();
      }
      this.clearSensitiveDrafts();
      this.invalidateTests();
    } catch (_) {
      throw new ConfigurationFailure('save_failed');
    }
  }

  registerSensitiveDraftClearer(clearer: () => void): number {
    const token = this.nextClearerToken;
    this.nextClearerToken += 1;
    this.sensitiveClearers.set(token, clearer);
    return token;
  }

  unregisterSensitiveDraftClearer(token: number): void {
    this.sensitiveClearers.delete(token);
  }

  clearSensitiveDrafts(): void {
    for (const clearer of this.sensitiveClearers.values()) {
      try {
        clearer();
      } catch (_) {}
    }
  }

  async register(input: RelayRegistrationInput): Promise<RelayAuthenticationOutcome> {
    if (this.relayAuthentication === undefined || !this.relayAuthentication.isConfigured()) {
      throw new ConfigurationFailure('service_unavailable');
    }
    if (!isEmail(input.email) || input.password.length < 12) {
      throw new ConfigurationFailure('invalid_draft');
    }
    try {
      const state = await this.relayAuthentication.register(input.email.trim(), input.password);
      if (!state.signedIn) {
        throw new ConfigurationFailure('save_failed');
      }
      this.invalidateTests();
      if (this.chatRuntime !== undefined) { await this.chatRuntime.refreshConfiguration(); }
      return { signedIn: true };
    } catch (error) {
      if (error instanceof ConfigurationFailure) {
        throw error;
      }
      throw new ConfigurationFailure('save_failed');
    }
  }

  async login(input: RelayLoginInput): Promise<RelayAuthenticationOutcome> {
    if (this.relayAuthentication === undefined || !this.relayAuthentication.isConfigured()) {
      throw new ConfigurationFailure('service_unavailable');
    }
    if (!isEmail(input.email) || input.password.length === 0) {
      throw new ConfigurationFailure('invalid_draft');
    }
    try {
      const state = await this.relayAuthentication.login(input.email.trim(), input.password);
      if (!state.signedIn) {
        throw new ConfigurationFailure('save_failed');
      }
      if (this.chatRuntime !== undefined) { await this.chatRuntime.refreshConfiguration(); }
      return { signedIn: true };
    } catch (error) {
      // Login deliberately gives the same local result for an absent account
      // and a wrong password. The relay has already reduced both to a safe
      // authentication category, so this remains enumeration-safe.
      if (error instanceof RelayOperationFailure && error.error.kind === 'authentication') {
        throw new ConfigurationFailure('invalid_credentials');
      }
      throw new ConfigurationFailure('save_failed');
    }
  }

  async signOut(): Promise<void> {
    if (this.relayAuthentication === undefined) {
      throw new ConfigurationFailure('service_unavailable');
    }
    try {
      await this.relayAuthentication.signOut();
      this.clearSensitiveDrafts();
    } catch (_) {
      throw new ConfigurationFailure('save_failed');
    }
  }

  private requireVerified(model: ModelKind, revision: number | undefined): void {
    const verified = this.verified.get(model);
    if (revision === undefined || verified !== revision) {
      throw new ConfigurationFailure('not_tested');
    }
  }

  private invalidateModel(model: ModelKind): void {
    this.verified.delete(model);
  }

  private async hasAnyCredential(): Promise<boolean> {
    for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
      if (await this.vault.has(DEFAULT_MODEL_CATALOG[index].kind)) {
        return true;
      }
    }
    return false;
  }
}

function hasText(value: string | undefined): boolean {
  return value !== undefined && value.trim().length > 0;
}

function profileFor(profiles: Array<RelayProfile>, kind: ModelKind): RelayProfile | undefined {
  for (let index = 0; index < profiles.length; index += 1) {
    if (profiles[index].kind === kind) { return profiles[index]; }
  }
  return undefined;
}

function settingsFor(input: SettingsCommitInput, kind: ModelKind): ModelSettingsDraft | undefined {
  for (let index = 0; index < input.models.length; index += 1) {
    if (input.models[index].modelKind === kind) {
      return input.models[index];
    }
  }
  return undefined;
}

function safeModelsFromRelay(profiles: Array<RelayProfile>): Array<SafeModelConfiguration> {
  const models: Array<SafeModelConfiguration> = [];
  for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
    const definition = DEFAULT_MODEL_CATALOG[index];
    const profile = profileFor(profiles, definition.kind);
    models.push({
      modelKind: definition.kind,
      baseUrl: profile?.baseUrl ?? definition.baseUrl,
      modelId: profile?.modelId ?? definition.modelId,
      configured: profile?.keyConfigured === true
    });
  }
  return models;
}

async function safeModelsFromVault(vault: ApiKeyVaultPort): Promise<Array<SafeModelConfiguration>> {
  const models: Array<SafeModelConfiguration> = [];
  for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
    const definition = DEFAULT_MODEL_CATALOG[index];
    models.push({
      modelKind: definition.kind,
      baseUrl: definition.baseUrl,
      modelId: definition.modelId,
      configured: await vault.has(definition.kind)
    });
  }
  return models;
}

function isEmail(value: string): boolean {
  const normalized = value.trim();
  return normalized.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalized);
}
