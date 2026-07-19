import { TangbaoPalette, TangbaoTokens } from '../../design/DesignTokens';

/**
 * A presentational-only ribbon. It intentionally accepts no stream state:
 * later chat code can opt in for the active assistant bubble without coupling
 * visual motion to the transport layer.
 */
@Component
export struct SugarWrapperRibbon {
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB',
    surface: '#FFFFFF',
    surfaceMuted: '#EEEDF8',
    primary: '#7667F2',
    primarySoft: '#E8E5FF',
    accent: '#F06B86',
    textPrimary: '#202230',
    textSecondary: '#74788C',
    outline: '#DEDFE8',
    ribbon: '#B8B0FF'
  };
  @Prop reducedMotion: boolean = false;
  @State ribbonProgress: number = 0;

  aboutToAppear(): void {
    if (!this.reducedMotion) {
      this.ribbonProgress = 1;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height(4)
        .backgroundColor(this.palette.primarySoft)
        .borderRadius(TangbaoTokens.radius.pill)

      if (this.reducedMotion) {
        Row()
          .width(42)
          .height(4)
          .backgroundColor(this.palette.accent)
          .borderRadius(TangbaoTokens.radius.pill)
      } else {
        Row()
          .width(52)
          .height(4)
          .backgroundColor(this.palette.ribbon)
          .opacity(0.9)
          .borderRadius(TangbaoTokens.radius.pill)
          .translate({ x: this.ribbonProgress * 190 - 52 })
          .animation({ duration: TangbaoTokens.motion.ribbonDuration })
      }
    }
    .width('100%')
    .height(4)
    .clip(true)
  }
}
