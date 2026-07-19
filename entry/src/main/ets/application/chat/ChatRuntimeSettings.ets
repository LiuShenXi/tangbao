import { ChatRuntimeSettings, ChatRuntimeSettingsPort } from '../../domain/ports/ChatPorts';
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
 * in the bundled profiles. No vault is accepted or consulted here.
 */
export class PreferencesChatRuntimeSettings implements ChatRuntimeSettingsPort {
  private readonly preferences: AppSettingsRepository;

  constructor(preferences: AppSettingsRepository) {
    this.preferences = preferences;
  }

  async load(): Promise<ChatRuntimeSettings> {
    const settings = await this.preferences.load();
    return {
      baseUrl: settings.baseUrl,
      profiles: [profileFrom(TERRA_MODEL_PROFILE, settings.terra), profileFrom(SOL_MODEL_PROFILE, settings.sol)],
      lastModelKind: settings.lastModelKind,
      terraEffort: settings.terraEffort,
      solEffort: settings.solEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    await this.preferences.saveLastModel(selection.profile.kind);
    await this.preferences.saveEffort(selection.profile.kind, selection.effort);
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
