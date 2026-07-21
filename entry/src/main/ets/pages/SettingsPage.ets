import {
  AppRoute,
  LIGHT_PALETTE,
  scaledTextSize,
  TangbaoPalette,
  TangbaoTokens
} from '../design/DesignTokens';
import { ConnectionStatus, ConnectionTestResult } from '../application/configuration/ConfigurationContracts';
import { ConfigurationPageService, getConfigurationPageService } from '../application/configuration/ApplicationRuntime';
import { ReasoningEffort } from '../domain/model/ModelProfile';
import { TokenUsageSummary, emptyTokenUsageSummary } from '../domain/usage/TokenUsagePolicy';
import { UsageSummaryCard } from '../components/settings/UsageSummaryCard';
import { promptAction } from '@kit.ArkUI';

@Component
export struct SettingsPage {
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;
  @Link reducedMotion: boolean;
  @Link currentRoute: AppRoute;
  @State baseUrl: string = '';
  @State terraModelId: string = '';
  @State terraDisplayName: string = '';
  @State solModelId: string = '';
  @State solDisplayName: string = '';
  @State terraEffort: ReasoningEffort = 'medium';
  @State solEffort: ReasoningEffort = 'medium';
  @State terraKey: string = '';
  @State solKey: string = '';
  @State terraConfigured: boolean = false;
  @State solConfigured: boolean = false;
  @State terraStatus: ConnectionStatus = 'idle';
  @State solStatus: ConnectionStatus = 'idle';
  @State terraMessage: string = '';
  @State solMessage: string = '';
  @State formMessage: string = '';
  @State saving: boolean = false;
  @State terraRevision: number = 0;
  @State solRevision: number = 0;
  @State terraNeedsTest: boolean = false;
  @State solNeedsTest: boolean = false;
  @State usageSummary: TokenUsageSummary = emptyTokenUsageSummary();
  @State usageLoading: boolean = false;
  @State usageMessage: string = '';
  private clearerToken: number = 0;

  aboutToAppear(): void {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    this.clearerToken = service.registerSensitiveDraftClearer(() => this.clearSensitiveFields());
    this.loadSnapshot(service);
    this.loadUsageSummary(service);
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

  private async loadSnapshot(service: ConfigurationPageService): Promise<void> {
    try {
      const snapshot = await service.loadSnapshot();
      this.baseUrl = snapshot.baseUrl;
      this.terraModelId = snapshot.terraModelId;
      this.terraDisplayName = snapshot.terraDisplayName;
      this.solModelId = snapshot.solModelId;
      this.solDisplayName = snapshot.solDisplayName;
      this.terraEffort = snapshot.terraEffort;
      this.solEffort = snapshot.solEffort;
      this.terraConfigured = snapshot.terraConfigured;
      this.solConfigured = snapshot.solConfigured;
      this.terraKey = '';
      this.solKey = '';
      this.terraNeedsTest = false;
      this.solNeedsTest = false;
      this.terraStatus = 'idle';
      this.solStatus = 'idle';
    } catch (_) {
      this.formMessage = '无法读取设置，请稍后重试。';
    }
  }

  private async loadUsageSummary(service: ConfigurationPageService): Promise<void> {
    this.usageLoading = true;
    this.usageMessage = '';
    try {
      this.usageSummary = await service.loadUsageSummary();
    } catch (_) {
      // A reporting read must not hide settings or imply a provider failure.
      this.usageMessage = '暂时无法汇总本地用量，请稍后再试。';
    } finally {
      this.usageLoading = false;
    }
  }

  private clearSensitiveFields(): void {
    this.terraKey = '';
    this.solKey = '';
    this.markBothForTest();
  }

  private markBothForTest(): void {
    this.terraRevision += 1;
    this.solRevision += 1;
    this.terraNeedsTest = true;
    this.solNeedsTest = true;
    this.terraStatus = 'idle';
    this.solStatus = 'idle';
    this.terraMessage = '';
    this.solMessage = '';
    const service = this.service();
    if (service !== undefined) {
      service.invalidateTests();
    }
  }

  private markModelForTest(model: 'terra' | 'sol'): void {
    if (model === 'terra') {
      this.terraRevision += 1;
      this.terraNeedsTest = true;
      this.terraStatus = 'idle';
      this.terraMessage = '';
    } else {
      this.solRevision += 1;
      this.solNeedsTest = true;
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
      modelId: model === 'terra' ? this.terraModelId : this.solModelId,
      effort: model === 'terra' ? this.terraEffort : this.solEffort,
      revision: revision,
      credentialOverride: model === 'terra'
        ? (this.terraKey.length > 0 ? this.terraKey : undefined)
        : (this.solKey.length > 0 ? this.solKey : undefined)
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

  private async save(): Promise<void> {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = '配置服务正在准备，请稍后重试。';
      return;
    }
    this.formMessage = '';
    this.saving = true;
    try {
      await service.saveSettings({
        baseUrl: this.baseUrl,
        terraModelId: this.terraModelId,
        terraDisplayName: this.terraDisplayName,
        solModelId: this.solModelId,
        solDisplayName: this.solDisplayName,
        terraEffort: this.terraEffort,
        solEffort: this.solEffort,
        terraKey: this.terraKey,
        solKey: this.solKey,
        terraRevision: this.terraNeedsTest ? this.terraRevision : undefined,
        solRevision: this.solNeedsTest ? this.solRevision : undefined
      });
      await this.loadSnapshot(service);
      await this.loadUsageSummary(service);
      AppStorage.setOrCreate('tangbao.bootstrap.phase', this.terraConfigured || this.solConfigured ? 'ready' : 'needsOnboarding');
    } catch (error) {
      this.formMessage = error instanceof Error ? error.message : '设置未能保存，请重试。';
    } finally {
      this.saving = false;
    }
  }

  private async confirmClearKey(model: 'terra' | 'sol'): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '清除 ' + (model === 'terra' ? 'Terra' : 'Sol') + ' 密钥？',
      message: '清除后该模型无法发送请求，需重新输入并测试。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '清除', color: this.palette.accent }]
    });
    if (response.index !== 1) {
      return;
    }
    const service = this.service();
    if (service === undefined) {
      return;
    }
    try {
      await service.clearModelCredential(model);
      await this.loadSnapshot(service);
      AppStorage.setOrCreate('tangbao.bootstrap.phase', this.terraConfigured || this.solConfigured ? 'ready' : 'needsOnboarding');
    } catch (error) {
      this.formMessage = error instanceof Error ? error.message : '无法清除密钥。';
    }
  }

  private async confirmClearChats(): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '清空全部聊天数据？',
      message: '这会删除本地会话、消息与附件缓存，不会删除已配置的密钥。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '清空聊天', color: this.palette.accent }]
    });
    if (response.index !== 1) {
      return;
    }
    try {
      const service = this.service();
      if (service !== undefined) {
        await service.clearChats();
        await this.loadUsageSummary(service);
      }
    } catch (error) {
      this.formMessage = error instanceof Error ? error.message : '无法清空聊天数据。';
    }
  }

  private async confirmResetAll(): Promise<void> {
    const response: promptAction.ShowDialogSuccessResponse = await this.getUIContext().getPromptAction().showDialog({
      title: '重置全部应用配置？',
      message: '这会删除两个已配置密钥、非敏感设置和本地聊天数据，并返回配置引导。',
      buttons: [{ text: '取消', color: this.palette.textSecondary }, { text: '重置全部', color: this.palette.accent }]
    });
    if (response.index !== 1) {
      return;
    }
    try {
      const service = this.service();
      if (service !== undefined) {
        await service.resetAll();
        this.usageSummary = emptyTokenUsageSummary();
        this.usageMessage = '';
      }
      AppStorage.setOrCreate('tangbao.bootstrap.phase', 'needsOnboarding');
      this.currentRoute = 'onboarding';
    } catch (error) {
      this.formMessage = error instanceof Error ? error.message : '无法完成重置。';
    }
  }

  @Builder
  private effortPicker(model: 'terra' | 'sol'): void {
    Row({ space: TangbaoTokens.space.xs }) {
      Button('标准')
        .backgroundColor((model === 'terra' ? this.terraEffort : this.solEffort) === 'medium' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .height(TangbaoTokens.control.minimumTouchTarget)
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText((model === 'terra' ? 'Terra' : 'Sol') + ' 标准思考强度')
        .onClick(() => { if (model === 'terra') { this.terraEffort = 'medium'; } else { this.solEffort = 'medium'; } })
      Button('深入')
        .backgroundColor((model === 'terra' ? this.terraEffort : this.solEffort) === 'high' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .height(TangbaoTokens.control.minimumTouchTarget)
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText((model === 'terra' ? 'Terra' : 'Sol') + ' 深入思考强度')
        .onClick(() => { if (model === 'terra') { this.terraEffort = 'high'; } else { this.solEffort = 'high'; } })
      Button('最高')
        .backgroundColor((model === 'terra' ? this.terraEffort : this.solEffort) === 'xhigh' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .height(TangbaoTokens.control.minimumTouchTarget)
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText((model === 'terra' ? 'Terra' : 'Sol') + ' 最高思考强度')
        .onClick(() => { if (model === 'terra') { this.terraEffort = 'xhigh'; } else { this.solEffort = 'xhigh'; } })
    }
  }

  build() {
    Scroll() {
      Column({ space: TangbaoTokens.space.lg }) {
        Column({ space: TangbaoTokens.space.sm }) {
          Text('服务与隐私设置')
            .fontSize(scaledTextSize(TangbaoTokens.type.display, this.systemFontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette.textPrimary)
          Text('已保存的密钥不会显示；留空表示保留当前密钥。')
            .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: TangbaoTokens.space.sm }) {
          Text('服务 Base URL').fontColor(this.palette.textPrimary)
          TextInput({ text: this.baseUrl, placeholder: 'https://example.com/v1' })
            .type(InputType.Normal)
            .enableAutoFill(false)
            .maxLength(512)
            .height(TangbaoTokens.control.minimumTouchTarget)
            .accessibilityText('服务 Base URL')
            .onChange((value: string) => { this.baseUrl = value; this.markBothForTest(); })
        }
        .width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        Column({ space: TangbaoTokens.space.sm }) {
          Text('Terra').fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale)).fontColor(this.palette.textPrimary)
          TextInput({ text: this.terraDisplayName, placeholder: '显示名称' })
            .maxLength(64).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Terra 显示名称').onChange((value: string) => this.terraDisplayName = value)
          TextInput({ text: this.terraModelId, placeholder: '模型 ID' })
            .maxLength(128).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Terra 模型 ID').onChange((value: string) => { this.terraModelId = value; this.markModelForTest('terra'); })
          TextInput({ text: this.terraKey, placeholder: this.terraConfigured ? '已配置；留空保留' : '未配置；输入密钥' })
            .type(InputType.Password).enableAutoFill(false).copyOption(CopyOptions.None).showPasswordIcon(false)
            .maxLength(512).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Terra 密钥')
            .onChange((value: string) => { this.terraKey = value; this.markModelForTest('terra'); })
          Text(this.terraConfigured ? '密钥：已配置' : '密钥：未配置')
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.textSecondary)
          this.effortPicker('terra')
          Row() {
            Text(this.statusLabel(this.terraStatus, this.terraMessage)).layoutWeight(1)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.terraStatus === 'failed' ? this.palette.accent : this.palette.textSecondary)
            Button(this.terraStatus === 'testing' ? '测试中' : '测试 Terra')
              .height(TangbaoTokens.control.minimumTouchTarget).enabled(this.terraStatus !== 'testing').accessibilityText('测试 Terra 连接')
              .onClick(() => this.testModel('terra'))
          }
          Button('清除 Terra 密钥').height(TangbaoTokens.control.minimumTouchTarget).backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.accent)
            .accessibilityText('清除 Terra 密钥').onClick(() => this.confirmClearKey('terra'))
        }
        .width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        Column({ space: TangbaoTokens.space.sm }) {
          Text('Sol').fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale)).fontColor(this.palette.textPrimary)
          TextInput({ text: this.solDisplayName, placeholder: '显示名称' })
            .maxLength(64).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Sol 显示名称').onChange((value: string) => this.solDisplayName = value)
          TextInput({ text: this.solModelId, placeholder: '模型 ID' })
            .maxLength(128).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Sol 模型 ID').onChange((value: string) => { this.solModelId = value; this.markModelForTest('sol'); })
          TextInput({ text: this.solKey, placeholder: this.solConfigured ? '已配置；留空保留' : '未配置；输入密钥' })
            .type(InputType.Password).enableAutoFill(false).copyOption(CopyOptions.None).showPasswordIcon(false)
            .maxLength(512).height(TangbaoTokens.control.minimumTouchTarget).accessibilityText('Sol 密钥')
            .onChange((value: string) => { this.solKey = value; this.markModelForTest('sol'); })
          Text(this.solConfigured ? '密钥：已配置' : '密钥：未配置')
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.textSecondary)
          this.effortPicker('sol')
          Row() {
            Text(this.statusLabel(this.solStatus, this.solMessage)).layoutWeight(1)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.solStatus === 'failed' ? this.palette.accent : this.palette.textSecondary)
            Button(this.solStatus === 'testing' ? '测试中' : '测试 Sol')
              .height(TangbaoTokens.control.minimumTouchTarget).enabled(this.solStatus !== 'testing').accessibilityText('测试 Sol 连接')
              .onClick(() => this.testModel('sol'))
          }
          Button('清除 Sol 密钥').height(TangbaoTokens.control.minimumTouchTarget).backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.accent)
            .accessibilityText('清除 Sol 密钥').onClick(() => this.confirmClearKey('sol'))
        }
        .width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        Row() {
          Column({ space: TangbaoTokens.space.xs }) {
            Text('减少动态效果').fontColor(this.palette.textPrimary)
            Text('将糖纸光带切换为静态强调线。').fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.textSecondary)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.reducedMotion }).selectedColor(this.palette.primary)
            .accessibilityText('减少动态效果')
            .onChange((isOn: boolean) => this.reducedMotion = isOn)
        }
        .width('100%').padding(TangbaoTokens.space.lg).backgroundColor(this.palette.surface).borderRadius(TangbaoTokens.radius.card)

        UsageSummaryCard({
          summary: this.usageSummary,
          loading: this.usageLoading,
          unavailableMessage: this.usageMessage,
          palette: this.palette,
          systemFontScale: this.systemFontScale
        })

        if (this.formMessage.length > 0) {
          Text(this.formMessage).fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale)).fontColor(this.palette.accent)
        }
        Button(this.saving ? '正在保存…' : '保存设置')
          .width('100%').height(52).enabled(!this.saving).backgroundColor(this.palette.primary).fontColor('#FFFFFF')
          .accessibilityText('保存设置').onClick(() => this.save())
        Button('清空全部聊天数据')
          .width('100%').height(TangbaoTokens.control.minimumTouchTarget).backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.primary)
          .accessibilityText('清空全部聊天数据').onClick(() => this.confirmClearChats())
        Button('重置全部应用配置')
          .width('100%').height(TangbaoTokens.control.minimumTouchTarget).backgroundColor(this.palette.surfaceMuted).fontColor(this.palette.accent)
          .accessibilityText('重置全部应用配置').onClick(() => this.confirmResetAll())
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding({ left: TangbaoTokens.space.xl, right: TangbaoTokens.space.xl, bottom: TangbaoTokens.space.xxl })
    }
    .width('100%').height('100%')
  }
}
