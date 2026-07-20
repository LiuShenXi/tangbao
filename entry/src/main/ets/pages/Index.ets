import { AppRoute, resolveTangbaoPalette, scaledTextSize, TangbaoPalette, TangbaoTokens } from '../design/DesignTokens';
import { OnboardingPage } from './OnboardingPage';
import { ChatPage } from './ChatPage';
import { SettingsPage } from './SettingsPage';

type BootstrapPhase = 'bootstrapping' | 'needsOnboarding' | 'ready';

@Entry
@Component
struct Index {
  @StorageLink('tangbao.system.isDark') systemIsDark: boolean = false;
  @StorageLink('tangbao.system.fontScale') systemFontScale: number = 1;
  @StorageLink('tangbao.bootstrap.phase') bootstrapPhase: BootstrapPhase = 'bootstrapping';
  // A ready bootstrap must open chat. The needsOnboarding branch renders the
  // onboarding page independently, so first-run behavior remains unchanged.
  @State currentRoute: AppRoute = 'chat';
  @State reducedMotion: boolean = false;

  private palette(): TangbaoPalette {
    return resolveTangbaoPalette(this.systemIsDark);
  }

  private routeTitle(): string {
    if (this.currentRoute === 'chat') {
      return '聊天';
    }
    if (this.currentRoute === 'settings') {
      return '设置';
    }
    return '开始使用';
  }

  @Builder
  private routeContent(palette: TangbaoPalette): void {
    if (this.currentRoute === 'chat') {
      ChatPage({
        palette: palette,
        systemFontScale: this.systemFontScale,
        reducedMotion: this.reducedMotion,
        currentRoute: this.$currentRoute
      });
    } else {
      SettingsPage({
        palette: palette,
        systemFontScale: this.systemFontScale,
        currentRoute: this.$currentRoute,
        reducedMotion: this.$reducedMotion
      });
    }
  }

  build() {
    Navigation() {
      Column() {
        if (this.bootstrapPhase === 'bootstrapping') {
          Column({ space: TangbaoTokens.space.lg }) {
            LoadingProgress()
              .color(this.palette().primary)
            Text('正在准备安全配置…')
              .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
              .fontColor(this.palette().textSecondary)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.bootstrapPhase === 'needsOnboarding') {
          OnboardingPage({
            palette: this.palette(),
            systemFontScale: this.systemFontScale,
            currentRoute: this.$currentRoute
          });
        } else {
          if (this.currentRoute !== 'chat') {
            Row() {
              Text(this.routeTitle())
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.palette().textSecondary)
                .maxFontScale(2)
              Blank()
              if (this.currentRoute !== 'settings') {
                Button('设置')
                  .backgroundColor(this.palette().surfaceMuted)
                  .fontColor(this.palette().primary)
                  .fontSize(13)
                  .borderRadius(TangbaoTokens.radius.chip)
                  .accessibilityText('打开设置')
                  .onClick(() => this.currentRoute = 'settings')
              }
            }
            .width('100%')
            .height(56)
            .padding({ left: TangbaoTokens.space.xl, right: TangbaoTokens.space.xl })
            .backgroundColor(this.palette().background)
          }

          this.routeContent(this.palette());
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.palette().background)
    }
    .hideTitleBar(true)
    .mode(NavigationMode.Stack)
    .backgroundColor(this.palette().background)
  }
}
