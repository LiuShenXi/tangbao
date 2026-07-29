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
  /** The structured thinking card reuses the dots without a competing label. */
  @Prop showLabel: boolean = true;
  /** State-driven ticks remain reliable when the status lives in a LazyForEach row. */
  @State activeDot: number = 0;
  private timerId: number | undefined = undefined;

  aboutToAppear(): void {
    if (shouldAnimateLiveStatus(this.reducedMotion) && this.timerId === undefined) {
      this.timerId = setInterval((): void => {
        this.activeDot = (this.activeDot + 1) % 3;
      }, 220);
    }
  }

  aboutToDisappear(): void {
    if (this.timerId !== undefined) {
      clearInterval(this.timerId);
      this.timerId = undefined;
    }
  }

  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
  }

  private dotEmphasis(index: number): number {
    const distance = (this.activeDot - index + 3) % 3;
    return distance === 0 ? 1 : distance === 1 ? 0.56 : 0.28;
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
  private animatedDot(color: string, index: number): void {
    Row()
      .width(6)
      .height(6)
      .backgroundColor(color)
      .borderRadius(TangbaoTokens.radius.pill)
      .opacity(this.dotEmphasis(index))
      .scale({ x: 0.76 + this.dotEmphasis(index) * 0.24, y: 0.76 + this.dotEmphasis(index) * 0.24 })
      .animation({
        duration: 180,
        curve: Curve.EaseInOut
      })
  }

  @Builder
  private progressDots(): void {
    Row({ space: 3 }) {
      if (shouldAnimateLiveStatus(this.reducedMotion)) {
        this.animatedDot(this.palette.primary, 0)
        this.animatedDot(this.palette.ribbon, 1)
        this.animatedDot(this.palette.primarySoft, 2)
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
    if (this.status.length > 0 || !this.showLabel) {
      Row({ space: TangbaoTokens.space.xs }) {
        this.progressDots()
        if (this.showLabel) {
          Text(this.status)
            .layoutWeight(1)
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textSecondary)
            .lineHeight(20)
            .maxFontScale(2)
        }
      }
      .width('100%')
      .constraintSize({ minHeight: 28 })
      .accessibilityText(this.showLabel ? this.status : '正在处理')
      .alignItems(VerticalAlign.Center)
    }
  }
}
