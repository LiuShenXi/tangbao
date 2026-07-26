import { AppRoute, LIGHT_PALETTE, scaledTextSize, TangbaoPalette, TangbaoTokens } from '../design/DesignTokens';
import { ConfigurationPageService, getConfigurationPageService } from '../application/configuration/ApplicationRuntime';
import { ConnectionStatus, ConnectionTestInput, ModelSettingsInput } from '../application/configuration/ConfigurationContracts';
import { ModelKind, displayModelName } from '../domain/model/ModelProfile';
import { TokenUsageSummary, emptyTokenUsageSummary } from '../domain/usage/TokenUsagePolicy';
import { UsageSummaryCard } from '../components/settings/UsageSummaryCard';
import { promptAction } from '@kit.ArkUI';

/**
 * Each card keeps the entire user decision loop together: edit, validate,
 * inspect the safe result, then save that exact model. No card needs a page
 * footer action to become usable.
 */
@Component
export struct SettingsPage {
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;
  @Link reducedMotion: boolean;
  @Link currentRoute: AppRoute;
  @State solBaseUrl: string = '';
  @State terraBaseUrl: string = '';
  @State grokBaseUrl: string = '';
  @State solModelId: string = '';
  @State terraModelId: string = '';
  @State grokModelId: string = '';
  @State solKey: string = '';
  @State terraKey: string = '';
  @State grokKey: string = '';
  @State solConfigured: boolean = false;
  @State terraConfigured: boolean = false;
  @State grokConfigured: boolean = false;
  @State solTestStatus: ConnectionStatus = 'idle';
  @State terraTestStatus: ConnectionStatus = 'idle';
  @State grokTestStatus: ConnectionStatus = 'idle';
  @State solTestMessage: string = '';
  @State terraTestMessage: string = '';
  @State grokTestMessage: string = '';
  @State solRevision: number = 1;
  @State terraRevision: number = 1;
  @State grokRevision: number = 1;
  @State activeAction: string = '';
  @State formMessage: string = '';
  @State usageSummary: TokenUsageSummary = emptyTokenUsageSummary();
  @State usageLoading: boolean = false;
  @State usageMessage: string = '';
  @State signingOut: boolean = false;
  private clearerToken: number = 0;

  aboutToAppear(): void {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    this.clearerToken = service.registerSensitiveDraftClearer(() => this.clearSensitiveDraft());
    void this.loadSnapshot(service);
    void this.loadUsageSummary(service);
  }

  aboutToDisappear(): void {
    this.clearSensitiveDraft();
    const service = this.service();
    if (service !== undefined && this.clearerToken > 0) service.unregisterSensitiveDraftClearer(this.clearerToken);
    this.clearerToken = 0;
  }

  private service(): ConfigurationPageService | undefined { return getConfigurationPageService(); }

  private async loadSnapshot(service: ConfigurationPageService): Promise<void> {
    try {
      const snapshot = await service.loadSnapshot();
      for (let index = 0; index < snapshot.models.length; index += 1) {
        const model = snapshot.models[index];
        this.replaceBaseUrl(model.modelKind, model.baseUrl);
        this.replaceModelId(model.modelKind, model.modelId);
        this.setConfigured(model.modelKind, model.configured);
      }
    } catch (_) {
      this.formMessage = '无法读取模型配置，请稍后重试。';
    }
  }

  private async loadUsageSummary(service: ConfigurationPageService): Promise<void> {
    this.usageLoading = true;
    this.usageMessage = '';
    try {
      this.usageSummary = await service.loadUsageSummary();
    } catch (_) {
      this.usageMessage = '暂时无法汇总本地用量，请稍后再试。';
    } finally {
      this.usageLoading = false;
    }
  }

  private clearSensitiveDraft(): void {
    this.solKey = '';
    this.terraKey = '';
    this.grokKey = '';
  }

  private baseUrlFor(model: ModelKind): string {
    if (model === 'sol') return this.solBaseUrl;
    if (model === 'terra') return this.terraBaseUrl;
    return this.grokBaseUrl;
  }

  private replaceBaseUrl(model: ModelKind, value: string): void {
    if (model === 'sol') this.solBaseUrl = value;
    else if (model === 'terra') this.terraBaseUrl = value;
    else this.grokBaseUrl = value;
  }

  private setBaseUrl(model: ModelKind, value: string): void {
    this.replaceBaseUrl(model, value);
    this.invalidateValidation(model);
  }

  private modelIdFor(model: ModelKind): string {
    if (model === 'sol') return this.solModelId;
    if (model === 'terra') return this.terraModelId;
    return this.grokModelId;
  }

  private replaceModelId(model: ModelKind, value: string): void {
    if (model === 'sol') this.solModelId = value;
    else if (model === 'terra') this.terraModelId = value;
    else this.grokModelId = value;
  }

  private setModelId(model: ModelKind, value: string): void {
    this.replaceModelId(model, value);
    this.invalidateValidation(model);
  }

  private keyFor(model: ModelKind): string {
    if (model === 'sol') return this.solKey;
    if (model === 'terra') return this.terraKey;
    return this.grokKey;
  }

  private setKey(model: ModelKind, value: string): void {
    if (model === 'sol') this.solKey = value;
    else if (model === 'terra') this.terraKey = value;
    else this.grokKey = value;
    this.invalidateValidation(model);
  }

  private clearKey(model: ModelKind): void {
    if (model === 'sol') this.solKey = '';
    else if (model === 'terra') this.terraKey = '';
    else this.grokKey = '';
  }

  private configuredFor(model: ModelKind): boolean {
    if (model === 'sol') return this.solConfigured;
    if (model === 'terra') return this.terraConfigured;
    return this.grokConfigured;
  }

  private setConfigured(model: ModelKind, value: boolean): void {
    if (model === 'sol') this.solConfigured = value;
    else if (model === 'terra') this.terraConfigured = value;
    else this.grokConfigured = value;
  }

  private validationStatusFor(model: ModelKind): ConnectionStatus {
    if (model === 'sol') return this.solTestStatus;
    if (model === 'terra') return this.terraTestStatus;
    return this.grokTestStatus;
  }

  private setValidationStatus(model: ModelKind, value: ConnectionStatus): void {
    if (model === 'sol') this.solTestStatus = value;
    else if (model === 'terra') this.terraTestStatus = value;
    else this.grokTestStatus = value;
  }

  private validationMessageFor(model: ModelKind): string {
    if (model === 'sol') return this.solTestMessage;
    if (model === 'terra') return this.terraTestMessage;
    return this.grokTestMessage;
  }

  private setValidationMessage(model: ModelKind, value: string): void {
    if (model === 'sol') this.solTestMessage = value;
    else if (model === 'terra') this.terraTestMessage = value;
    else this.grokTestMessage = value;
  }

  private revisionFor(model: ModelKind): number {
    if (model === 'sol') return this.solRevision;
    if (model === 'terra') return this.terraRevision;
    return this.grokRevision;
  }

  private invalidateValidation(model: ModelKind): void {
    if (model === 'sol') this.solRevision += 1;
    else if (model === 'terra') this.terraRevision += 1;
    else this.grokRevision += 1;
    this.setValidationStatus(model, 'idle');
    this.setValidationMessage(model, '');
  }

  private configuredPlaceholder(model: ModelKind): string {
    return this.configuredFor(model) ? '留空则保留服务端已保存的密钥' : '输入 API 密钥';
  }

  private isTesting(model: ModelKind): boolean { return this.activeAction === 'test-' + model; }
  private isSaving(model: ModelKind): boolean { return this.activeAction === 'save-' + model; }
  private isBusy(): boolean { return this.activeAction.length > 0; }

  private canTest(model: ModelKind): boolean {
    return this.baseUrlFor(model).trim().length > 0 && this.modelIdFor(model).trim().length > 0 &&
      (this.configuredFor(model) || this.keyFor(model).trim().length > 0);
  }

  private testInput(model: ModelKind): ConnectionTestInput {
    return {
      modelKind: model,
      baseUrl: this.baseUrlFor(model),
      modelId: this.modelIdFor(model),
      displayName: this.modelIdFor(model),
      effort: 'medium',
      revision: this.revisionFor(model),
      credentialOverride: this.keyFor(model)
    };
  }

  private saveInput(model: ModelKind): ModelSettingsInput {
    return {
      modelKind: model,
      baseUrl: this.baseUrlFor(model),
      modelId: this.modelIdFor(model),
      revision: this.revisionFor(model),
      apiKey: this.keyFor(model)
    };
  }

  private async validateProfile(model: ModelKind): Promise<void> {
    const service = this.service();
    if (service === undefined) {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, '配置服务正在准备，请稍后重试。');
      return;
    }
    if (!this.canTest(model)) {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, this.configuredFor(model) ? '请填写服务地址和模型 ID。' : '请填写服务地址、模型 ID 和 API 密钥。');
      return;
    }
    this.activeAction = 'test-' + model;
    this.setValidationStatus(model, 'testing');
    this.setValidationMessage(model, '正在验证配置…');
    try {
      const result = await service.test(this.testInput(model));
      this.setValidationStatus(model, result.status);
      if (result.status === 'connected') {
        this.setValidationMessage(model, this.configuredFor(model) ? '验证成功，点击保存配置。' : '验证成功，点击保存并开始聊天。');
      } else {
        this.setValidationMessage(model, result.message);
      }
    } catch (_) {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, '验证未完成，请稍后重试。');
    } finally {
      this.activeAction = '';
    }
  }

  private async saveProfile(model: ModelKind): Promise<void> {
    if (this.validationStatusFor(model) !== 'connected') {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, '请先验证配置。');
      return;
    }
    const service = this.service();
    if (service === undefined) {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, '配置服务正在准备，请稍后重试。');
      return;
    }
    const enterChat = !this.hasAnyConfigured();
    this.activeAction = 'save-' + model;
    try {
      await service.saveSettings({ models: [this.saveInput(model)] });
      this.clearKey(model);
      await this.loadSnapshot(service);
      await this.loadUsageSummary(service);
      this.setValidationStatus(model, 'connected');
      this.setValidationMessage(model, enterChat ? '已保存，正在打开聊天。' : '已保存。');
      if (enterChat) {
        this.currentRoute = 'chat';
      }
    } catch (_) {
      this.setValidationStatus(model, 'failed');
      this.setValidationMessage(model, '保存未完成，请重新验证后再试。');
    } finally {
      this.activeAction = '';
    }
  }

  private hasAnyConfigured(): boolean {
    return this.solConfigured || this.terraConfigured || this.grokConfigured;
  }

  private validationCopy(model: ModelKind): string {
    const message = this.validationMessageFor(model);
    if (message.length > 0) return message;
    return this.configuredFor(model) ? '已保存。留空 API 密钥会继续使用服务端密钥。' : '填写后先验证，再保存并启用。';
  }

  private async confirmClearChats(): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '清空全部聊天数据？',
      message: '这会删除本地会话、消息与附件缓存，不会删除已经配置的 API 密钥。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '清空聊天', color: this.palette.accent }]
    });
    if (response.index !== 1) return;
    try {
      const service = this.service();
      if (service !== undefined) {
        await service.clearChats();
        await this.loadUsageSummary(service);
      }
    } catch (_) {
      this.formMessage = '无法清空聊天数据。';
    }
  }

  private async confirmResetAll(): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '退出登录并重置本地数据？',
      message: '这会退出当前账户，清除本地非敏感设置和本地聊天数据。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '重置全部', color: this.palette.accent }]
    });
    if (response.index !== 1) return;
    try {
      const service = this.service();
      if (service !== undefined) {
        await service.resetAll();
        this.usageSummary = emptyTokenUsageSummary();
        this.usageMessage = '';
      }
      AppStorage.setOrCreate('tangbao.bootstrap.phase', 'needsOnboarding');
      this.currentRoute = 'onboarding';
    } catch (_) {
      this.formMessage = '无法完成重置。';
    }
  }

  private async confirmSignOut(): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '退出登录？',
      message: '退出登录会移除本机可用的登录会话，不会删除本地聊天数据。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '退出登录', color: this.palette.accent }]
    });
    if (response.index !== 1) return;
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '账户服务正在准备，请稍后重试。';
      return;
    }
    this.signingOut = true;
    this.formMessage = '';
    try {
      await service.signOut();
      this.clearSensitiveDraft();
      AppStorage.setOrCreate('tangbao.bootstrap.phase', 'needsOnboarding');
      this.currentRoute = 'onboarding';
    } catch (_) {
      this.formMessage = '退出登录暂未完成，请稍后重试。';
    } finally {
      this.signingOut = false;
    }
  }

  @Builder
  private validationStatus(model: ModelKind): void {
    Text(this.validationCopy(model))
      .width('100%')
      .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
      .fontColor(this.validationStatusFor(model) === 'failed' ? this.palette.accent : (this.validationStatusFor(model) === 'connected' ? this.palette.primary : this.palette.textSecondary))
      .accessibilityText(this.validationCopy(model))
  }

  @Builder
  private profileCard(model: ModelKind): void {
    Column({ space: TangbaoTokens.space.sm }) {
      Text('模型 ID').fontColor(this.palette.textPrimary)
      TextInput({ text: this.modelIdFor(model), placeholder: displayModelName(model) })
        .type(InputType.Normal)
        .enableAutoFill(false)
        .maxLength(128)
        .height(TangbaoTokens.control.minimumTouchTarget)
        .enabled(!this.isBusy())
        .accessibilityText(displayModelName(model) + ' 模型 ID')
        .onChange((value: string): void => this.setModelId(model, value))
      Text('服务 Base URL').fontColor(this.palette.textPrimary)
      TextInput({ text: this.baseUrlFor(model), placeholder: 'https://api.monasapi.com/v1' })
        .type(InputType.Normal)
        .enableAutoFill(false)
        .maxLength(512)
        .height(TangbaoTokens.control.minimumTouchTarget)
        .enabled(!this.isBusy())
        .accessibilityText(displayModelName(model) + ' 服务 Base URL')
        .onChange((value: string): void => this.setBaseUrl(model, value))
      Text('API 密钥').fontColor(this.palette.textPrimary)
      TextInput({ text: this.keyFor(model), placeholder: this.configuredPlaceholder(model) })
        .type(InputType.Password)
        .enableAutoFill(false)
        .copyOption(CopyOptions.None)
        .showPasswordIcon(false)
        .maxLength(512)
        .height(TangbaoTokens.control.minimumTouchTarget)
        .enabled(!this.isBusy())
        .accessibilityText(displayModelName(model) + ' API 密钥')
        .onChange((value: string): void => this.setKey(model, value))
      this.validationStatus(model)
      Row({ space: TangbaoTokens.space.sm }) {
        Button(this.isTesting(model) ? '正在验证…' : '验证配置')
          .layoutWeight(1)
          .height(TangbaoTokens.control.minimumTouchTarget)
          .enabled(!this.isBusy())
          .backgroundColor(this.palette.surfaceMuted)
          .fontColor(this.palette.primary)
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText(displayModelName(model) + ' 验证配置')
          .onClick((): void => { void this.validateProfile(model); })
        Button(this.isSaving(model) ? '正在保存…' : (this.configuredFor(model) ? '保存配置' : '保存并开始聊天'))
          .layoutWeight(1)
          .height(TangbaoTokens.control.minimumTouchTarget)
          .enabled(!this.isBusy() && this.validationStatusFor(model) === 'connected')
          .backgroundColor(this.palette.primary)
          .fontColor(this.palette.surface)
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText(displayModelName(model) + ' 保存配置')
          .onClick((): void => { void this.saveProfile(model); })
      }
      .width('100%')
    }
    .width('100%')
    .padding(TangbaoTokens.space.lg)
    .backgroundColor(this.palette.surface)
    .borderRadius(TangbaoTokens.radius.card)
  }

  build() {
    Scroll() {
      Column({ space: TangbaoTokens.space.lg }) {
        Column({ space: TangbaoTokens.space.sm }) {
          Text('模型配置')
            .fontSize(scaledTextSize(TangbaoTokens.type.display, this.systemFontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.textPrimary)
          Text('三个默认模型已预填。先验证一张模型，验证成功后保存并开始聊天。')
            .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
          if (this.hasAnyConfigured()) {
            Button('进入聊天')
              .width('100%')
              .height(TangbaoTokens.control.minimumTouchTarget)
              .backgroundColor(this.palette.primarySoft)
              .fontColor(this.palette.primary)
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText('进入聊天')
              .onClick((): void => { this.currentRoute = 'chat'; })
          }
        }.width('100%').alignItems(HorizontalAlign.Start)

        this.profileCard('sol')
        this.profileCard('terra')
        this.profileCard('grok')

        Row() {
          Column({ space: TangbaoTokens.space.xs }) {
            Text('减少动态效果').fontColor(this.palette.textPrimary)
            Text('将糖纸光带切换为静态强调线。').fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.textSecondary)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.reducedMotion }).selectedColor(this.palette.primary)
            .accessibilityText('减少动态效果').onChange((isOn: boolean): void => { this.reducedMotion = isOn; })
        }.width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        UsageSummaryCard({ summary: this.usageSummary, loading: this.usageLoading, unavailableMessage: this.usageMessage, palette: this.palette, systemFontScale: this.systemFontScale })

        Column({ space: TangbaoTokens.space.sm }) {
          Text('账户').fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale)).fontColor(this.palette.textPrimary)
          Text('当前登录会话会在设备锁定和重启后保留。退出登录不会删除本地聊天数据。')
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.textSecondary)
          Button(this.signingOut ? '正在退出登录…' : '退出登录')
            .width('100%').height(TangbaoTokens.control.minimumTouchTarget).enabled(!this.signingOut)
            .backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.accent).borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('退出当前账户').onClick((): void => { void this.confirmSignOut(); })
        }.width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        if (this.formMessage.length > 0) {
          Text(this.formMessage).fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.accent)
        }
        Button('清空全部聊天数据').width('100%').height(TangbaoTokens.control.minimumTouchTarget)
          .backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.primary).accessibilityText('清空全部聊天数据')
          .onClick((): void => { void this.confirmClearChats(); })
        Button('重置全部应用配置').width('100%').height(TangbaoTokens.control.minimumTouchTarget)
          .backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.accent).accessibilityText('重置全部应用配置')
          .onClick((): void => { void this.confirmResetAll(); })
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: TangbaoTokens.space.xl, right: TangbaoTokens.space.xl, bottom: TangbaoTokens.space.xxl })
    }.width('100%').height('100%')
  }
}
