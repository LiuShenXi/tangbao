import { ModelKind, ReasoningEffort, isReasoningEffort } from '../../domain/model/ModelProfile';
import { normalizeBaseUrl } from '../../domain/url/UrlPolicy';

export const DEFAULT_SERVICE_BASE_URL = 'https://api.monasapi.com/v1';

export interface SavedModelDetails {
  modelId: string;
  displayName: string;
}

export interface AppSettings {
  baseUrl: string;
  onboardingComplete: boolean;
  lastModelKind: ModelKind;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
  grokEffort: ReasoningEffort;
  terra: SavedModelDetails;
  sol: SavedModelDetails;
  grok: SavedModelDetails;
}

/** Only non-sensitive settings keys are allowed in Preferences. */
interface SettingsKeys {
  baseUrl: string;
  onboarding: string;
  lastModel: string;
  terraEffort: string;
  solEffort: string;
  grokEffort: string;
  terraModelId: string;
  terraDisplayName: string;
  solModelId: string;
  solDisplayName: string;
  grokModelId: string;
  grokDisplayName: string;
}

export const SETTINGS_KEYS: SettingsKeys = {
  baseUrl: 'service_base_url',
  onboarding: 'onboarding_complete',
  lastModel: 'last_model_kind',
  terraEffort: 'terra_effort',
  solEffort: 'sol_effort',
  grokEffort: 'grok_effort',
  terraModelId: 'terra_model_id',
  terraDisplayName: 'terra_display_name',
  solModelId: 'sol_model_id',
  solDisplayName: 'sol_display_name',
  grokModelId: 'grok_model_id',
  grokDisplayName: 'grok_display_name'
};

export interface PreferenceStore {
  has(key: string): Promise<boolean>;
  getString(key: string, fallback: string): Promise<string>;
  getBoolean(key: string, fallback: boolean): Promise<boolean>;
  putString(key: string, value: string): Promise<void>;
  putBoolean(key: string, value: boolean): Promise<void>;
  clear(): Promise<void>;
  flush(): Promise<void>;
}

export interface BootstrapSettings {
  settings: AppSettings;
  /** True only when a persisted, strict HTTPS URL was present and valid. */
  hasStrictBaseUrl: boolean;
}

export class PreferencesFailure extends Error {
  readonly code: 'invalid_base_url' | 'invalid_model_metadata' | 'storage_failure';

  constructor(code: 'invalid_base_url' | 'invalid_model_metadata' | 'storage_failure') {
    super(messageForPreferenceFailure(code));
    this.code = code;
  }
}

/**
 * All validation and key ownership live here so fake tests can verify the
 * Preferences contract without importing a platform Kit.
 */
export class AppSettingsRepository {
  private readonly store: PreferenceStore;

  constructor(store: PreferenceStore) {
    this.store = store;
  }

  async load(): Promise<AppSettings> {
    try {
      const rawBaseUrl = await this.store.getString(SETTINGS_KEYS.baseUrl, DEFAULT_SERVICE_BASE_URL);
      const normalizedBaseUrl = normalizeBaseUrl(rawBaseUrl);
      const baseUrl = normalizedBaseUrl.valid ? normalizedBaseUrl.value : DEFAULT_SERVICE_BASE_URL;
      const lastModelValue = await this.store.getString(SETTINGS_KEYS.lastModel, 'terra');
      const terraEffortValue = await this.store.getString(SETTINGS_KEYS.terraEffort, 'medium');
      const solEffortValue = await this.store.getString(SETTINGS_KEYS.solEffort, 'medium');
      const grokEffortValue = await this.store.getString(SETTINGS_KEYS.grokEffort, 'medium');
      return {
        baseUrl: baseUrl,
        onboardingComplete: await this.store.getBoolean(SETTINGS_KEYS.onboarding, false),
        lastModelKind: lastModelValue === 'sol' || lastModelValue === 'grok' ? lastModelValue : 'terra',
        terraEffort: toReasoningEffort(terraEffortValue),
        solEffort: toReasoningEffort(solEffortValue),
        grokEffort: toReasoningEffort(grokEffortValue),
        terra: {
          modelId: await this.store.getString(SETTINGS_KEYS.terraModelId, 'gpt-5.6-terra'),
          displayName: await this.store.getString(SETTINGS_KEYS.terraDisplayName, 'gpt-5.6-terra')
        },
        sol: {
          modelId: await this.store.getString(SETTINGS_KEYS.solModelId, 'gpt-5.6-sol'),
          displayName: await this.store.getString(SETTINGS_KEYS.solDisplayName, 'gpt-5.6-sol')
        },
        grok: {
          modelId: await this.store.getString(SETTINGS_KEYS.grokModelId, 'grok-4.5'),
          displayName: await this.store.getString(SETTINGS_KEYS.grokDisplayName, 'grok-4.5')
        }
      };
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  /**
   * Startup must distinguish a default shown to a new user from an actually
   * persisted service root. It never trusts the legacy onboarding marker.
   */
  async loadForBootstrap(): Promise<BootstrapSettings> {
    try {
      const rawBaseUrl = await this.store.getString(SETTINGS_KEYS.baseUrl, '');
      return {
        settings: await this.load(),
        hasStrictBaseUrl: (await this.store.has(SETTINGS_KEYS.baseUrl)) && normalizeBaseUrl(rawBaseUrl).valid
      };
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async saveBaseUrl(value: string): Promise<string> {
    const normalized = normalizeBaseUrl(value);
    if (!normalized.valid) {
      throw new PreferencesFailure('invalid_base_url');
    }
    await this.persist(async () => {
      await this.store.putString(SETTINGS_KEYS.baseUrl, normalized.value);
    });
    return normalized.value;
  }

  async saveOnboardingComplete(value: boolean): Promise<void> {
    await this.persist(async () => {
      await this.store.putBoolean(SETTINGS_KEYS.onboarding, value);
    });
  }

  async saveLastModel(modelKind: ModelKind): Promise<void> {
    await this.persist(async () => {
      await this.store.putString(SETTINGS_KEYS.lastModel, modelKind);
    });
  }

  async saveEffort(modelKind: ModelKind, effort: ReasoningEffort): Promise<void> {
    if (!isReasoningEffort(effort)) {
      throw new PreferencesFailure('invalid_model_metadata');
    }
    await this.persist(async () => {
      const key = modelKind === 'sol' ? SETTINGS_KEYS.solEffort : modelKind === 'terra' ? SETTINGS_KEYS.terraEffort : SETTINGS_KEYS.grokEffort;
      await this.store.putString(key, effort);
    });
  }

  async saveEditableModelDetails(modelKind: ModelKind, modelId: string, displayName: string): Promise<void> {
    const safeModelId = normalizeEditableText(modelId, 128);
    const safeDisplayName = normalizeEditableText(displayName, 64);
    if (safeModelId === undefined || safeDisplayName === undefined) {
      throw new PreferencesFailure('invalid_model_metadata');
    }
    await this.persist(async () => {
      if (modelKind === 'sol') {
        await this.store.putString(SETTINGS_KEYS.solModelId, safeModelId);
        await this.store.putString(SETTINGS_KEYS.solDisplayName, safeDisplayName);
      } else if (modelKind === 'terra') {
        await this.store.putString(SETTINGS_KEYS.terraModelId, safeModelId);
        await this.store.putString(SETTINGS_KEYS.terraDisplayName, safeDisplayName);
      } else {
        await this.store.putString(SETTINGS_KEYS.grokModelId, safeModelId);
        await this.store.putString(SETTINGS_KEYS.grokDisplayName, safeDisplayName);
      }
    });
  }

  /** Clears only this app's non-secret preferences; credentials live elsewhere. */
  async clearAll(): Promise<void> {
    await this.persist(async () => {
      await this.store.clear();
    });
  }

  /** Platform preference failures may include implementation details, never expose them to callers. */
  private async persist(write: () => Promise<void>): Promise<void> {
    try {
      await write();
      await this.store.flush();
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }
}

function normalizeEditableText(value: string, maximumLength: number): string | undefined {
  const normalized = value.trim();
  if (normalized.length === 0 || normalized.length > maximumLength || hasControlCharacter(normalized)) {
    return undefined;
  }
  return normalized;
}

function toReasoningEffort(value: string): ReasoningEffort {
  if (value === 'high') {
    return 'high';
  }
  if (value === 'xhigh') {
    return 'xhigh';
  }
  return 'medium';
}

function hasControlCharacter(value: string): boolean {
  for (let index = 0; index < value.length; index += 1) {
    const code = value.charCodeAt(index);
    if (code <= 0x1f || code === 0x7f) {
      return true;
    }
  }
  return false;
}

function messageForPreferenceFailure(code: 'invalid_base_url' | 'invalid_model_metadata' | 'storage_failure'): string {
  if (code === 'invalid_base_url') {
    return 'Use a complete HTTPS service address without account details, a query, or a fragment.';
  }
  if (code === 'invalid_model_metadata') {
    return 'Check the model identifier and display name.';
  }
  return 'Settings could not be saved.';
}
