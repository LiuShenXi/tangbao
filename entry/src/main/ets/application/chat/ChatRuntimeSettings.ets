import { ApiKeyVaultPort, ChatRuntimeSettings, ChatRuntimeSettingsPort } from '../../domain/ports/ChatPorts';
import {
  ModelKind,
  ModelProfile,
  ModelSelection,
  SOL_MODEL_PROFILE,
  TERRA_MODEL_PROFILE
} from '../../domain/model/ModelProfile';
import { AppSettings, AppSettingsRepository, SavedModelDetails } from '../../infrastructure/preferences/PreferencePolicy';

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
      solEffort: settings.solEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    await this.preferences.saveLastModel(selection.profile.kind);
    await this.preferences.saveEffort(selection.profile.kind, selection.effort);
  }

  private async configuredProfiles(settings: AppSettings): Promise<Array<ModelProfile>> {
    const profiles: Array<ModelProfile> = [];
    if (await this.vault.has('terra')) {
      profiles.push(profileFrom(TERRA_MODEL_PROFILE, settings.terra));
    }
    if (await this.vault.has('sol')) {
      profiles.push(profileFrom(SOL_MODEL_PROFILE, settings.sol));
    }
    return profiles;
  }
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
  return kind === 'terra' ? settings.terraEffort : settings.solEffort;
}
