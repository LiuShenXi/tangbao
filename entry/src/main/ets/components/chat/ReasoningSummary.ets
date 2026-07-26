import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';

/**
 * Presents an explicitly supplied, user-safe relay summary. It is deliberately
 * named a summary rather than reasoning detail so it never implies access to
 * hidden chain-of-thought.
 */
@Component
export struct ReasoningSummary {
  @Prop summary: string = '';
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @State expanded: boolean = false;

  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
  }

  private hasSummary(): boolean {
    return this.summary.trim().length > 0;
  }

  @Builder
  private chevron(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(8)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: this.expanded ? -42 : 42 })
        .translate({ x: -3, y: 0 })
      Row()
        .width(8)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: this.expanded ? 42 : -42 })
        .translate({ x: 3, y: 0 })
    }
    .width(18)
    .height(18)
  }

  build() {
    if (this.hasSummary()) {
      Column({ space: TangbaoTokens.space.xs }) {
        Button() {
          Row({ space: TangbaoTokens.space.sm }) {
            Text('思考摘要')
              .layoutWeight(1)
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .fontColor(this.palette.textSecondary)
              .fontWeight(FontWeight.Medium)
              .maxFontScale(2)
            this.chevron(this.palette.textSecondary)
          }
          .width('100%')
          .height('100%')
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
          .backgroundColor(Color.Transparent)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height(TangbaoTokens.control.minimumTouchTarget)
        .padding(0)
        .backgroundColor(this.palette.surfaceMuted)
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText(this.expanded ? '收起思考摘要' : '展开思考摘要')
        .onClick((): void => { this.expanded = !this.expanded; })

        if (this.expanded) {
          Text(this.summary.trim())
            .width('100%')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textPrimary)
            .lineHeight(20)
            .maxFontScale(2)
            .accessibilityText('思考摘要：' + this.summary.trim())
        }
      }
      .width('100%')
    }
  }
}
