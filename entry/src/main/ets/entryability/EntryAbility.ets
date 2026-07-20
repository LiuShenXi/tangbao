import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { Configuration } from '@ohos.app.ability.Configuration';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';
import { ApplicationBootstrapState, ApplicationContainer } from '../application/bootstrap/ApplicationContainer';
import {
  clearChatPageService,
  clearConfigurationPageService,
  installChatPageService,
  installConfigurationPageService
} from '../application/configuration/ApplicationRuntime';

const FOLLOW_SYSTEM_COLOR_MODE: boolean = false;

export default class EntryAbility extends UIAbility {
  private container: ApplicationContainer | undefined = undefined;

  private publishSystemSettings(configuration: Configuration): void {
    const isDark = FOLLOW_SYSTEM_COLOR_MODE &&
      configuration.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    const fontScale = configuration.fontSizeScale && configuration.fontSizeScale > 0
      ? configuration.fontSizeScale
      : 1;
    AppStorage.setOrCreate('tangbao.system.isDark', isDark);
    AppStorage.setOrCreate('tangbao.system.fontScale', fontScale);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.publishSystemSettings(this.context.config);
    AppStorage.setOrCreate('tangbao.bootstrap.phase', 'bootstrapping');
    this.initializeApplication();
    windowStage.loadContent('pages/Index', () => {});
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.publishSystemSettings(newConfig);
  }

  onBackground(): void {
    if (this.container !== undefined) {
      void this.container.getChatOrchestrator().onBackground();
    }
  }

  onDestroy(): void {
    this.container?.getConfigurationService().clearSensitiveDrafts();
    if (this.container !== undefined) {
      void this.container.getChatOrchestrator().onBackground();
    }
    clearChatPageService();
    clearConfigurationPageService();
  }

  private async initializeApplication(): Promise<void> {
    try {
      this.container = new ApplicationContainer(this.context);
      installConfigurationPageService(this.container.getConfigurationService());
      installChatPageService(this.container.getChatOrchestrator());
      const state = await this.container.initialize();
      this.publishBootstrapState(state, true);
    } catch (_) {
      // Startup remains usable for onboarding/recovery. Platform error detail is
      // intentionally not copied into AppStorage or any visible/UI log state.
      AppStorage.setOrCreate('tangbao.bootstrap.ready', false);
      AppStorage.setOrCreate('tangbao.bootstrap.phase', 'needsOnboarding');
    }
  }

  private publishBootstrapState(state: ApplicationBootstrapState, ready: boolean): void {
    AppStorage.setOrCreate('tangbao.bootstrap.ready', ready);
    AppStorage.setOrCreate('tangbao.bootstrap.phase', state.onboardingRequired ? 'needsOnboarding' : 'ready');
    AppStorage.setOrCreate('tangbao.bootstrap.onboardingRequired', state.onboardingRequired);
    AppStorage.setOrCreate('tangbao.bootstrap.baseUrl', state.baseUrl);
    AppStorage.setOrCreate('tangbao.bootstrap.lastModelKind', state.lastModelKind);
    AppStorage.setOrCreate('tangbao.bootstrap.terraEffort', state.terraEffort);
    AppStorage.setOrCreate('tangbao.bootstrap.solEffort', state.solEffort);
  }
}
