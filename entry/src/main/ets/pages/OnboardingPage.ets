import {
  AppRoute,
  LIGHT_PALETTE,
  scaledTextSize,
  TangbaoPalette,
  TangbaoTokens
} from '../design/DesignTokens';
import { AccountAuthMode, accountAuthMessage } from '../application/chat/ChatUiContracts';
import {
  ConfigurationFailure,
  RelayLoginInput,
  RelayRegistrationInput
} from '../application/configuration/ConfigurationContracts';
import { ConfigurationPageService, getConfigurationPageService } from '../application/configuration/ApplicationRuntime';

/** First-release relay account entry. Provider keys are intentionally absent. */
@Component
export struct OnboardingPage {
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;
  @Link currentRoute: AppRoute;
  @State authMode: AccountAuthMode = 'register';
  @State email: string = '';
  @State password: string = '';
  @State formMessage: string = '';
  @State submitting: boolean = false;
  private clearerToken: number = 0;

  aboutToAppear(): void {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = accountAuthMessage(this.authMode, 'service_unavailable');
      return;
    }
    this.clearerToken = service.registerSensitiveDraftClearer(() => this.clearSensitiveFields());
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

  private clearSensitiveFields(): void {
    this.password = '';
  }

  private canSubmit(): boolean {
    const passwordReady = this.authMode === 'register' ? this.password.length >= 12 : this.password.length > 0;
    return !this.submitting && this.email.trim().length > 0 && passwordReady;
  }

  private switchMode(mode: AccountAuthMode): void {
    if (this.authMode === mode) {
      return;
    }
    this.authMode = mode;
    this.formMessage = '';
  }

  private failureMessage(error: Object): string {
    if (error instanceof ConfigurationFailure) {
      if (error.code === 'invalid_draft' || error.code === 'invalid_credentials' || error.code === 'service_unavailable' || error.code === 'save_failed') {
        return accountAuthMessage(this.authMode, error.code);
      }
    }
    return accountAuthMessage(this.authMode, 'save_failed');
  }

  private completeSignedIn(): void {
    this.clearSensitiveFields();
    AppStorage.setOrCreate('tangbao.bootstrap.phase', 'ready');
    this.currentRoute = 'settings';
  }

  private async submit(): Promise<void> {
    const service = this.service();
    if (service === undefined) {
      this.formMessage = accountAuthMessage(this.authMode, 'service_unavailable');
      return;
    }
    if (!this.canSubmit()) {
      this.formMessage = accountAuthMessage(this.authMode, 'invalid_draft');
      return;
    }
    this.submitting = true;
    this.formMessage = '';
    try {
      if (this.authMode === 'register') {
        const input: RelayRegistrationInput = { email: this.email.trim(), password: this.password };
        const outcome = await service.register(input);
        if (outcome.signedIn === true) {
          this.completeSignedIn();
        }
      } else {
        const input: RelayLoginInput = { email: this.email.trim(), password: this.password };
        const outcome = await service.login(input);
        if (outcome.signedIn === true) {
          this.completeSignedIn();
        }
      }
    } catch (error) {
      this.formMessage = this.failureMessage(error);
    } finally {
      this.submitting = false;
    }
  }

  private heading(): string {
    return this.authMode === 'register' ? '创建你的账户' : '欢迎回来';
  }

  private modeSubtitle(): string {
    return this.authMode === 'register' ? '注册后先配置一张模型，即可开始聊天' : '登录后继续和糖包聊天';
  }

  private submitLabel(): string {
    if (this.submitting) {
      return this.authMode === 'register' ? '正在注册…' : '正在登录…';
    }
    return this.authMode === 'register' ? '创建并登录' : '登录';
  }

  build() {
    Scroll() {
      Column({ space: TangbaoTokens.space.hero }) {
        Column({ space: TangbaoTokens.space.xl }) {
          Image($r('app.media.start_window_icon'))
            .width(TangbaoTokens.control.minimumTouchTarget + TangbaoTokens.space.lg)
            .height(TangbaoTokens.control.minimumTouchTarget + TangbaoTokens.space.lg)
            .objectFit(ImageFit.Contain)
            .accessibilityText('糖包标志')

          Column({ space: TangbaoTokens.space.xs }) {
            Text('糖包')
              .width('100%')
              .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
              .fontWeight(FontWeight.Medium)
              .fontColor(this.palette.textPrimary)
              .textAlign(TextAlign.Center)
            Text('你的私人⼤模型对话助手')
              .width('100%')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.textSecondary)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)

        Column({ space: TangbaoTokens.space.lg }) {
          Column({ space: TangbaoTokens.space.xs }) {
            Text(this.heading())
              .width('100%')
              .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
              .fontColor(this.palette.textPrimary)
              .textAlign(TextAlign.Center)
            Text(this.modeSubtitle())
              .width('100%')
              .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
              .fontColor(this.palette.textSecondary)
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)

          Column({ space: TangbaoTokens.space.xs }) {
            Text('邮箱')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.textPrimary)
            TextInput({ text: this.email, placeholder: '请输入邮箱' })
              .type(InputType.Normal)
              .enableAutoFill(false)
              .maxLength(254)
              .height(TangbaoTokens.control.minimumTouchTarget + TangbaoTokens.space.xs)
              .enabled(!this.submitting)
              .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
              .backgroundColor(this.palette.surfaceMuted)
              .border({ width: 0.5, color: this.palette.outline })
              .borderRadius(TangbaoTokens.radius.card)
              .accessibilityText('邮箱地址')
              .onChange((value: string): void => { this.email = value; this.formMessage = ''; })
            Text('密码')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.textPrimary)
            TextInput({ text: this.password, placeholder: this.authMode === 'register' ? '至少 12 位密码' : '请输入密码' })
              .type(InputType.Password)
              .enableAutoFill(false)
              .copyOption(CopyOptions.None)
              .showPasswordIcon(false)
              .maxLength(128)
              .height(TangbaoTokens.control.minimumTouchTarget + TangbaoTokens.space.xs)
              .enabled(!this.submitting)
              .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
              .backgroundColor(this.palette.surfaceMuted)
              .border({ width: 0.5, color: this.palette.outline })
              .borderRadius(TangbaoTokens.radius.card)
              .accessibilityText('账户密码')
              .onChange((value: string): void => { this.password = value; this.formMessage = ''; })
          }
          .width('100%')
          .padding(TangbaoTokens.space.lg)
          .backgroundColor(this.palette.surface)
          .borderRadius(TangbaoTokens.radius.large)
          .alignItems(HorizontalAlign.Start)

          if (this.formMessage.length > 0) {
            Text(this.formMessage)
              .width('100%')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.accent)
              .textAlign(TextAlign.Center)
              .accessibilityText(this.formMessage)
          }

          Button(this.submitLabel())
            .width('100%')
            .height(TangbaoTokens.control.minimumTouchTarget + TangbaoTokens.space.sm)
            .enabled(this.canSubmit())
            .backgroundColor(this.palette.primary)
            .fontColor(this.palette.surface)
            .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
            .borderRadius(TangbaoTokens.radius.card)
            .accessibilityText(this.authMode === 'register' ? '创建账户并立即登录' : '登录账户')
            .onClick((): void => { void this.submit(); })

          Row({ space: TangbaoTokens.space.xs }) {
            Text(this.authMode === 'register' ? '已有账户？' : '还没有账户？')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.textSecondary)
            Button(this.authMode === 'register' ? '去登录' : '去注册')
              .height(TangbaoTokens.control.minimumTouchTarget)
              .enabled(!this.submitting)
              .backgroundColor(Color.Transparent)
              .fontColor(this.palette.primary)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .accessibilityText(this.authMode === 'register' ? '已有账户，切换到登录' : '还没有账户，切换到注册')
              .onClick((): void => this.switchMode(this.authMode === 'register' ? 'login' : 'register'))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ top: TangbaoTokens.space.hero + TangbaoTokens.space.sm, left: TangbaoTokens.space.xxl, right: TangbaoTokens.space.xxl, bottom: TangbaoTokens.space.xxl })
      .backgroundColor(this.palette.background)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette.background)
  }
}
