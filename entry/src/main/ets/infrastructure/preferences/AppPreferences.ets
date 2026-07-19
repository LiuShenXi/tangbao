import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import {
  AppSettingsRepository,
  PreferenceStore,
  PreferencesFailure
} from './PreferencePolicy';

const PREFERENCES_FILE = 'tangbao.settings';

/**
 * Preferences instances are context-owned and cached by the system. This
 * wrapper keeps one injected instance per application container and flushes
 * every write so onboarding/settings survive a process interruption.
 */
export class HarmonyPreferenceStore implements PreferenceStore {
  private instance: preferences.Preferences | undefined = undefined;
  private loading: Promise<preferences.Preferences> | undefined = undefined;
  private readonly context: common.Context;

  constructor(context: common.Context) {
    this.context = context;
  }

  async has(key: string): Promise<boolean> {
    try {
      return await (await this.getInstance()).has(key);
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async getString(key: string, fallback: string): Promise<string> {
    try {
      const value = await (await this.getInstance()).get(key, fallback);
      return typeof value === 'string' ? value : fallback;
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async getBoolean(key: string, fallback: boolean): Promise<boolean> {
    try {
      const value = await (await this.getInstance()).get(key, fallback);
      return typeof value === 'boolean' ? value : fallback;
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async putString(key: string, value: string): Promise<void> {
    try {
      await (await this.getInstance()).put(key, value);
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async putBoolean(key: string, value: boolean): Promise<void> {
    try {
      await (await this.getInstance()).put(key, value);
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async clear(): Promise<void> {
    try {
      await (await this.getInstance()).clear();
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  async flush(): Promise<void> {
    try {
      await (await this.getInstance()).flush();
    } catch (_) {
      throw new PreferencesFailure('storage_failure');
    }
  }

  private async getInstance(): Promise<preferences.Preferences> {
    try {
      if (this.instance !== undefined) {
        return this.instance;
      }
      if (this.loading === undefined) {
        this.loading = preferences.getPreferences(this.context, PREFERENCES_FILE);
      }
      this.instance = await this.loading;
      return this.instance;
    } catch (_) {
      this.loading = undefined;
      throw new PreferencesFailure('storage_failure');
    }
  }
}

/** Native application settings adapter; it contains no credential operation. */
export class AppPreferences extends AppSettingsRepository {
  constructor(context: common.Context) {
    super(new HarmonyPreferenceStore(context));
  }
}
