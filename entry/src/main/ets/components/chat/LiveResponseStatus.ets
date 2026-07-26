import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { shouldAnimateLiveStatus } from '../../application/chat/ChatUiContracts';

/**
 * Focused live-work presentation. The caller supplies already-safe typed UI
 * copy, so this component never receives transport events or provider data.
 */
@Component
export struct LiveResponseStatus {
  @Prop status: string = '';
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Prop reducedMotion: boolean = false;
  @State pulse: number = 0;

  aboutToAppear(): void {
    if (shouldAnimateLiveStatus(this.reducedMotion)) {
      this.pulse = 1;
    }
  }

  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
  }

  @Builder
  private staticDot(color: string): void {
    Row()
      .width(6)
      .height(6)
      .backgroundColor(color)
      .borderRadius(TangbaoTokens.radius.pill)
  }

  @Builder
  private animatedDot(color: string, delay: number): void {
    Row()
      .width(6)
      .height(6)
      .backgroundColor(color)
      .borderRadius(TangbaoTokens.radius.pill)
      .opacity(0.34 + this.pulse * 0.66)
      .scale({ x: 0.78 + this.pulse * 0.22, y: 0.78 + this.pulse * 0.22 })
      .animation({
        duration: 720,
        delay: delay,
        curve: Curve.EaseInOut,
        iterations: -1,
        playMode: PlayMode.Alternate
      })
  }

  @Builder
  private progressDots(): void {
    Row({ space: 3 }) {
      if (shouldAnimateLiveStatus(this.reducedMotion)) {
        this.animatedDot(this.palette.primary, 0)
        this.animatedDot(this.palette.ribbon, 160)
        this.animatedDot(this.palette.primarySoft, 320)
      } else {
        this.staticDot(this.palette.primary)
        this.staticDot(this.palette.ribbon)
        this.staticDot(this.palette.primarySoft)
      }
    }
    .width(24)
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
  }

  build() {
    if (this.status.length > 0) {
      Row({ space: TangbaoTokens.space.xs }) {
        this.progressDots()
        Text(this.status)
          .layoutWeight(1)
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontColor(this.palette.textSecondary)
          .lineHeight(20)
          .maxFontScale(2)
      }
      .width('100%')
      .constraintSize({ minHeight: 28 })
      .accessibilityText(this.status)
      .alignItems(VerticalAlign.Center)
    }
  }
}
