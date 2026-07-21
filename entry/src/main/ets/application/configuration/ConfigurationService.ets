import { ChatRepositoryPort, ApiKeyVaultPort, ChatRuntimeLifecyclePort } from '../../domain/ports/ChatPorts';
import { ModelKind } from '../../domain/model/ModelProfile';
import { AppSettingsRepository, AppSettings } from '../../infrastructure/preferences/PreferencePolicy';
import {
  ConfigurationFailure,
  ConnectionProbePort,
  ConnectionTestInput,
  ConnectionTestResult,
  OnboardingCommitInput,
  SafeConfigurationSnapshot,
  SettingsCommitInput
} from './ConfigurationContracts';
import { ConfigurationPageService } from './ApplicationRuntime';
import { UsageStatisticsPort } from '../usage/UsageStatistics';
import { TokenUsageSummary, emptyTokenUsageSummary } from '../../domain/usage/TokenUsagePolicy';

interface VerifiedRevision {
  terra?: number;
  sol?: number;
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
  private verified: VerifiedRevision = {};
  private readonly sensitiveClearers: Map<number, () => void> = new Map<number, () => void>();
  private nextClearerToken = 1;

  constructor(
    preferences: AppSettingsRepository,
    vault: ApiKeyVaultPort,
    probe: ConnectionProbePort,
    chats: ChatRepositoryPort,
    chatRuntime?: ChatRuntimeLifecyclePort,
    usageStatistics?: UsageStatisticsPort
  ) {
    this.preferences = preferences;
    this.vault = vault;
    this.probe = probe;
    this.chats = chats;
    this.chatRuntime = chatRuntime;
    this.usageStatistics = usageStatistics;
  }

  async loadSnapshot(): Promise<SafeConfigurationSnapshot> {
    const settings = await this.preferences.load();
    return {
      baseUrl: settings.baseUrl,
      terraModelId: settings.terra.modelId,
      terraDisplayName: settings.terra.displayName,
      solModelId: settings.sol.modelId,
      solDisplayName: settings.sol.displayName,
      terraEffort: settings.terraEffort,
      solEffort: settings.solEffort,
      terraConfigured: await this.vault.has('terra'),
      solConfigured: await this.vault.has('sol')
    };
  }

  async loadUsageSummary(): Promise<TokenUsageSummary> {
    // Keeping this optional protects the configuration recovery route if a
    // future storage migration has not supplied the reporting adapter yet.
    return this.usageStatistics === undefined ? emptyTokenUsageSummary() : await this.usageStatistics.loadSummary();
  }

  async test(input: ConnectionTestInput): Promise<ConnectionTestResult> {
    let result: ConnectionTestResult;
    try {
      result = await this.probe.probe(input);
    } catch (_) {
      result = { status: 'failed', category: 'unavailable', message: '服务暂不可用，请稍后重试。' };
    }
    if (result.status === 'connected') {
      if (input.modelKind === 'terra') {
        this.verified.terra = input.revision;
      } else {
        this.verified.sol = input.revision;
      }
    } else {
      this.invalidateModel(input.modelKind);
    }
    return result;
  }

  invalidateTests(model?: ModelKind): void {
    if (model === undefined) {
      this.verified = {};
      return;
    }
    this.invalidateModel(model);
  }

  async completeOnboarding(input: OnboardingCommitInput): Promise<void> {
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
    const current = await this.preferences.load();
    const terraChanged = hasConnectionChange(current, 'terra', input);
    const solChanged = hasConnectionChange(current, 'sol', input);
    const terraCandidate = hasText(input.terraKey) || await this.vault.has('terra');
    const solCandidate = hasText(input.solKey) || await this.vault.has('sol');
    if (terraChanged && terraCandidate) {
      this.requireVerified('terra', input.terraRevision);
    }
    if (solChanged && solCandidate) {
      this.requireVerified('sol', input.solRevision);
    }
    try {
      await this.preferences.saveBaseUrl(input.baseUrl);
      await this.preferences.saveEditableModelDetails('terra', input.terraModelId, input.terraDisplayName);
      await this.preferences.saveEditableModelDetails('sol', input.solModelId, input.solDisplayName);
      await this.preferences.saveEffort('terra', input.terraEffort);
      await this.preferences.saveEffort('sol', input.solEffort);
      if (hasText(input.terraKey)) {
        await this.vault.set('terra', input.terraKey!);
      }
      if (hasText(input.solKey)) {
        await this.vault.set('sol', input.solKey!);
      }
      await this.preferences.saveOnboardingComplete(await this.hasAnyCredential());
      if (this.chatRuntime !== undefined) {
        await this.chatRuntime.refreshConfiguration();
      }
      this.clearSensitiveDrafts();
      this.invalidateTests();
    } catch (error) {
      if (error instanceof ConfigurationFailure) {
        throw error;
      }
      throw new ConfigurationFailure('save_failed');
    }
  }

  async clearModelCredential(model: ModelKind): Promise<void> {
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
      await this.vault.remove('terra');
      await this.vault.remove('sol');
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

  private requireVerified(model: ModelKind, revision: number | undefined): void {
    const verified = model === 'terra' ? this.verified.terra : this.verified.sol;
    if (revision === undefined || verified !== revision) {
      throw new ConfigurationFailure('not_tested');
    }
  }

  private invalidateModel(model: ModelKind): void {
    if (model === 'terra') {
      this.verified.terra = undefined;
    } else {
      this.verified.sol = undefined;
    }
  }

  private async hasAnyCredential(): Promise<boolean> {
    return await this.vault.has('terra') || await this.vault.has('sol');
  }
}

function hasText(value: string | undefined): boolean {
  return value !== undefined && value.trim().length > 0;
}

function hasConnectionChange(current: AppSettings, model: ModelKind, input: SettingsCommitInput): boolean {
  if (current.baseUrl !== input.baseUrl.trim()) {
    return true;
  }
  const details = model === 'terra' ? current.terra : current.sol;
  const nextModelId = model === 'terra' ? input.terraModelId : input.solModelId;
  if (details.modelId !== nextModelId.trim()) {
    return true;
  }
  return model === 'terra' ? hasText(input.terraKey) : hasText(input.solKey);
}
