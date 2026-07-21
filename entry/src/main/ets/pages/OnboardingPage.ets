import {
  AppRoute,
  scaledTextSize,
  TangbaoPalette,
  TangbaoTokens
} from '../design/DesignTokens';
import { DEFAULT_SERVICE_BASE_URL } from '../infrastructure/preferences/PreferencePolicy';
import { ConnectionStatus, ConnectionTestResult } from '../application/configuration/ConfigurationContracts';
import { ConfigurationPageService, getConfigurationPageService } from '../application/configuration/ApplicationRuntime';

@Component
export struct OnboardingPage {
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Link currentRoute: AppRoute;
  @State baseUrl: string = DEFAULT_SERVICE_BASE_URL;
  @State terraKey: string = '';
  @State solKey: string = '';
  @State terraStatus: ConnectionStatus = 'idle';
  @State solStatus: ConnectionStatus = 'idle';
  @State terraMessage: string = '';
  @State solMessage: string = '';
  @State formMessage: string = '';
  @State saving: boolean = false;
  @State terraRevision: number = 0;
  @State solRevision: number = 0;
  private clearerToken: number = 0;

  aboutToAppear(): void {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    this.clearerToken = service.registerSensitiveDraftClearer(() => this.clearSensitiveFields());
    this.loadInitialBaseUrl(service);
  }

  aboutToDisappear(): void {
    this.clearSensitiveFields();
    const service = this.service();
    if (service !== undefined && this.clearerToken > 0) {
      service.unregisterSensitiveDraftClearer(this.clearerToken);
    }
    this.clearerToken = 0;
  }

  private service(): ConfigurationPageService | undefined {
    return getConfigurationPageService();
  }

  private async loadInitialBaseUrl(service: ConfigurationPageService): Promise<void> {
    try {
      const snapshot = await service.loadSnapshot();
      this.baseUrl = snapshot.baseUrl;
    } catch (_) {
      this.formMessage = '无法读取现有配置，请检查后重试。';
    }
  }

  private clearSensitiveFields(): void {
    this.terraKey = '';
    this.solKey = '';
    this.invalidateBoth();
  }

  private invalidateBoth(): void {
    this.terraRevision += 1;
    this.solRevision += 1;
    this.terraStatus = 'idle';
    this.solStatus = 'idle';
    this.terraMessage = '';
    this.solMessage = '';
    const service = this.service();
    if (service !== undefined) {
      service.invalidateTests();
    }
  }

  private invalidateModel(model: 'terra' | 'sol'): void {
    if (model === 'terra') {
      this.terraRevision += 1;
      this.terraStatus = 'idle';
      this.terraMessage = '';
    } else {
      this.solRevision += 1;
      this.solStatus = 'idle';
      this.solMessage = '';
    }
    const service = this.service();
    if (service !== undefined) {
      service.invalidateTests(model);
    }
  }

  private async testModel(model: 'terra' | 'sol'): Promise<void> {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    const revision = model === 'terra' ? this.terraRevision : this.solRevision;
    const credential = model === 'terra' ? this.terraKey : this.solKey;
    if (model === 'terra') {
      this.terraStatus = 'testing';
      this.terraMessage = '';
    } else {
      this.solStatus = 'testing';
      this.solMessage = '';
    }
    const result = await service.test({
      modelKind: model,
      baseUrl: this.baseUrl,
      modelId: model === 'terra' ? 'gpt-5.6-terra' : 'gpt-5.6-sol',
      effort: 'medium',
      revision: revision,
      credentialOverride: credential
    });
    if (revision !== (model === 'terra' ? this.terraRevision : this.solRevision)) {
      return;
    }
    this.applyTestResult(model, result);
  }

  private applyTestResult(model: 'terra' | 'sol', result: ConnectionTestResult): void {
    if (model === 'terra') {
      this.terraStatus = result.status;
      this.terraMessage = result.message;
    } else {
      this.solStatus = result.status;
      this.solMessage = result.message;
    }
  }

  private async finishOnboarding(): Promise<void> {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    this.saving = true;
    this.formMessage = '';
    try {
      await service.completeOnboarding({
        baseUrl: this.baseUrl,
        terraKey: this.terraKey,
        solKey: this.solKey,
        terraRevision: this.terraRevision,
        solRevision: this.solRevision
      });
      AppStorage.setOrCreate('tangbao.bootstrap.phase', 'ready');
      this.currentRoute = 'chat';
    } catch (error) {
      this.formMessage = error instanceof Error ? error.message : '配置未能保存，请重试。';
    } finally {
      this.saving = false;
    }
  }

  private statusLabel(status: ConnectionStatus, message: string): string {
    if (status === 'testing') {
      return '正在测试连接…';
    }
    if (status === 'connected') {
      return '已连接';
    }
    if (status === 'failed') {
      return message;
    }
    return '尚未测试';
  }

  build() {
    Scroll() {
      Column({ space: TangbaoTokens.space.lg }) {
        Column({ space: TangbaoTokens.space.sm }) {
          Text('糖包')
            .fontSize(scaledTextSize(TangbaoTokens.type.display, this.systemFontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.primary)
          Text('先连接你的 AI 服务')
            .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
            .fontColor(this.palette.textPrimary)
          Text('对话、图片和最近的对话上下文会发送到你配置的 AI 服务。请只配置你信任的服务。')
            .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
            .lineHeight(24)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: TangbaoTokens.space.xl })

        Column({ space: TangbaoTokens.space.sm }) {
          Text('服务 Base URL')
            .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
            .fontColor(this.palette.textPrimary)
          TextInput({ text: this.baseUrl, placeholder: 'https://example.com/v1' })
            .type(InputType.Normal)
            .enableAutoFill(false)
            .maxLength(512)
            .accessibilityText('服务 Base URL')
            .onChange((value: string) => { this.baseUrl = value; this.invalidateBoth(); })
        }
        .width('100%')
        .padding(TangbaoTokens.space.lg)
        .backgroundColor(this.palette.surface)
        .borderRadius(TangbaoTokens.radius.card)

        Column({ space: TangbaoTokens.space.sm }) {
          Text('Terra')
            .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
            .fontColor(this.palette.textPrimary)
          Text('可选：验证任意一个模型即可开始聊天。')
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
          TextInput({ text: this.terraKey, placeholder: '输入 Terra 密钥' })
            .type(InputType.Password)
            .enableAutoFill(false)
            .copyOption(CopyOptions.None)
            .showPasswordIcon(false)
            .maxLength(512)
            .accessibilityText('Terra 密钥')
            .onChange((value: string) => { this.terraKey = value; this.invalidateModel('terra'); })
          Row() {
            Text(this.statusLabel(this.terraStatus, this.terraMessage))
              .layoutWeight(1)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.terraStatus === 'failed' ? this.palette.accent : this.palette.textSecondary)
            Button(this.terraStatus === 'testing' ? '测试中' : '测试 Terra')
              .enabled(this.terraStatus !== 'testing' && !this.saving)
              .backgroundColor(this.palette.primarySoft)
              .fontColor(this.palette.primary)
              .accessibilityText('测试 Terra 连接')
              .onClick(() => this.testModel('terra'))
          }
        }
        .width('100%')
        .padding(TangbaoTokens.space.lg)
        .backgroundColor(this.palette.surface)
        .borderRadius(TangbaoTokens.radius.card)

        Column({ space: TangbaoTokens.space.sm }) {
          Text('Sol')
            .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
            .fontColor(this.palette.textPrimary)
          TextInput({ text: this.solKey, placeholder: '输入 Sol 密钥' })
            .type(InputType.Password)
            .enableAutoFill(false)
            .copyOption(CopyOptions.None)
            .showPasswordIcon(false)
            .maxLength(512)
            .accessibilityText('Sol 密钥')
            .onChange((value: string) => { this.solKey = value; this.invalidateModel('sol'); })
          Row() {
            Text(this.statusLabel(this.solStatus, this.solMessage))
              .layoutWeight(1)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.solStatus === 'failed' ? this.palette.accent : this.palette.textSecondary)
            Button(this.solStatus === 'testing' ? '测试中' : '测试 Sol')
              .enabled(this.solStatus !== 'testing' && !this.saving)
              .backgroundColor(this.palette.primarySoft)
              .fontColor(this.palette.primary)
              .accessibilityText('测试 Sol 连接')
              .onClick(() => this.testModel('sol'))
          }
        }
        .width('100%')
        .padding(TangbaoTokens.space.lg)
        .backgroundColor(this.palette.surface)
        .borderRadius(TangbaoTokens.radius.card)

        if (this.formMessage.length > 0) {
          Text(this.formMessage)
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.accent)
            .width('100%')
        }
        Button(this.saving ? '正在保存…' : '完成配置')
          .width('100%')
          .height(52)
          .enabled(!this.saving && (this.terraStatus === 'connected' || this.solStatus === 'connected'))
          .backgroundColor(this.palette.primary)
          .fontColor('#FFFFFF')
          .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
          .borderRadius(TangbaoTokens.radius.card)
          .accessibilityText('完成服务配置')
          .onClick(() => this.finishOnboarding())
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: TangbaoTokens.space.xl, right: TangbaoTokens.space.xl, bottom: TangbaoTokens.space.xxl })
    }
    .width('100%')
    .height('100%')
  }
}
