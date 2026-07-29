import { ThoughtProgressItem } from '../../application/chat/ChatUiContracts';
import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { LiveResponseStatus } from './LiveResponseStatus';

/**
 * A compact, typed activity timeline. Despite its historical filename this
 * component no longer renders reasoning text: hidden/provider reasoning never
 * crosses this boundary, including after a persisted-session reopen.
 */
@Component
export struct ReasoningSummary {
  @Prop timeline: Array<ThoughtProgressItem> = [];
  @Prop active: boolean = false;
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Prop reducedMotion: boolean = false;
  @State expanded: boolean = true;

  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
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

  @Builder
  private stageMarker(item: ThoughtProgressItem): void {
    Row()
      .width(7)
      .height(7)
      .backgroundColor(item.state === 'active' ? this.palette.primary : this.palette.ribbon)
      .borderRadius(TangbaoTokens.radius.pill)
  }

  @Builder
  private stage(item: ThoughtProgressItem): void {
    Row({ space: TangbaoTokens.space.sm }) {
      this.stageMarker(item)
      Text(item.label)
        .layoutWeight(1)
        .fontSize(this.textSize(TangbaoTokens.type.caption))
        .fontColor(item.state === 'active' ? this.palette.textPrimary : this.palette.textSecondary)
        .lineHeight(20)
        .maxFontScale(2)
    }
    .width('100%')
    .constraintSize({ minHeight: 24 })
    .alignItems(VerticalAlign.Center)
    .accessibilityText(item.label + (item.state === 'active' ? '，进行中' : '，已完成'))
  }

  build() {
    if (this.timeline.length > 0) {
      Column({ space: TangbaoTokens.space.xs }) {
        Button() {
          Row({ space: TangbaoTokens.space.sm }) {
            if (this.active) {
              LiveResponseStatus({
                palette: this.palette,
                systemFontScale: this.systemFontScale,
                reducedMotion: this.reducedMotion,
                showLabel: false
              })
              .width(24)
            }
            Text('思考过程')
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
        .accessibilityText(this.expanded ? '收起思考过程' : '展开思考过程')
        .onClick((): void => { this.expanded = !this.expanded; })

        if (this.expanded) {
          Column({ space: TangbaoTokens.space.xs }) {
            ForEach(this.timeline, (item: ThoughtProgressItem): void => {
              this.stage(item)
            }, (item: ThoughtProgressItem, index: number): string => item.label + '-' + index.toString())
          }
          .width('100%')
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm, bottom: TangbaoTokens.space.xs })
        }
      }
      .width('100%')
    }
  }
}
