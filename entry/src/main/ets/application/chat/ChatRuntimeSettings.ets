import { ApiKeyVaultPort, ChatRuntimeSettings, ChatRuntimeSettingsPort, RelayProfilePort } from '../../domain/ports/ChatPorts';
import {
  DEFAULT_MODEL_CATALOG,
  ModelKind,
  ModelProfile,
  ModelSelection,
  defaultModelProfile
} from '../../domain/model/ModelProfile';
import { AppSettings, AppSettingsRepository, SavedModelDetails } from '../../infrastructure/preferences/PreferencePolicy';
import { RelayProfile } from '../../domain/relay/RelayContracts';

/**
 * The application projection keeps provider identity structural: editable
 * model text comes from Preferences while aliases and capabilities stay fixed
 * in the bundled profiles. The vault is queried only with has(), never read.
 */
export class PreferencesChatRuntimeSettings implements ChatRuntimeSettingsPort {
  private readonly preferences: AppSettingsRepository;
  private readonly vault: ApiKeyVaultPort;

  constructor(preferences: AppSettingsRepository, vault: ApiKeyVaultPort) {
    this.preferences = preferences;
    this.vault = vault;
  }

  async load(): Promise<ChatRuntimeSettings> {
    const settings = await this.preferences.load();
    return {
      baseUrl: settings.baseUrl,
      profiles: await this.configuredProfiles(settings),
      lastModelKind: settings.lastModelKind,
      terraEffort: settings.terraEffort,
      solEffort: settings.solEffort,
      grokEffort: settings.grokEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    await this.preferences.saveLastModel(selection.profile.kind);
    await this.preferences.saveEffort(selection.profile.kind, selection.effort);
  }

  private async configuredProfiles(settings: AppSettings): Promise<Array<ModelProfile>> {
    const profiles: Array<ModelProfile> = [];
    for (let index = 0; index < DEFAULT_MODEL_CATALOG.length; index += 1) {
      const definition = DEFAULT_MODEL_CATALOG[index];
      if (await this.vault.has(definition.kind)) {
        profiles.push(profileFrom(defaultModelProfile(definition.kind), savedDetailsFor(settings, definition.kind)));
      }
    }
    return profiles;
  }
}

/** Active relay runtime: profile identity and configured state come only from the server. */
export class RelayChatRuntimeSettings implements ChatRuntimeSettingsPort {
  private readonly preferences: AppSettingsRepository;
  private readonly profiles: RelayProfilePort;

  constructor(preferences: AppSettingsRepository, profiles: RelayProfilePort) {
    this.preferences = preferences;
    this.profiles = profiles;
  }

  async load(): Promise<ChatRuntimeSettings> {
    const saved = await this.preferences.load();
    const relayProfiles = await this.profiles.listProfiles();
    const profiles: Array<ModelProfile> = [];
    for (let index = 0; index < relayProfiles.length; index += 1) {
      if (relayProfiles[index].keyConfigured) {
        profiles.push(modelProfileFromRelay(relayProfiles[index]));
      }
    }
    return {
      // This is no longer an upstream endpoint. It remains a benign legacy
      // preference projection while active requests use only relay profiles.
      baseUrl: saved.baseUrl,
      profiles: profiles,
      lastModelKind: saved.lastModelKind,
      terraEffort: saved.terraEffort,
      solEffort: saved.solEffort,
      grokEffort: saved.grokEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    await this.preferences.saveLastModel(selection.profile.kind);
    await this.preferences.saveEffort(selection.profile.kind, selection.effort);
  }
}

function modelProfileFromRelay(profile: RelayProfile): ModelProfile {
  const fixed = defaultModelProfile(profile.kind);
  return {
    kind: profile.kind,
    modelId: profile.modelId,
    displayName: profile.displayName,
    keyAlias: fixed.keyAlias,
    supportsVision: fixed.supportsVision,
    supportsWebSearch: fixed.supportsWebSearch,
    supportedEfforts: fixed.supportedEfforts.slice(),
    relayProfileRevision: profile.revision
  };
}

function profileFrom(fixed: ModelProfile, saved: SavedModelDetails): ModelProfile {
  return {
    kind: fixed.kind,
    modelId: saved.modelId,
    displayName: saved.displayName,
    keyAlias: fixed.keyAlias,
    supportsVision: fixed.supportsVision,
    supportsWebSearch: fixed.supportsWebSearch,
    supportedEfforts: fixed.supportedEfforts.slice()
  };
}

export function savedEffortFor(settings: ChatRuntimeSettings, kind: ModelKind): 'medium' | 'high' | 'xhigh' {
  if (kind === 'terra') return settings.terraEffort;
  if (kind === 'sol') return settings.solEffort;
  return settings.grokEffort;
}

function savedDetailsFor(settings: AppSettings, kind: ModelKind): SavedModelDetails {
  if (kind === 'terra') return settings.terra;
  if (kind === 'sol') return settings.sol;
  return settings.grok;
}
