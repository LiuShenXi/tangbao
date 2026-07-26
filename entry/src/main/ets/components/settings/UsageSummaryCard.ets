import { TokenUsageSummary, emptyTokenUsageSummary } from '../../domain/usage/TokenUsagePolicy';
import { UsageDisplayRow, usageDisplayRows } from '../../application/usage/UsagePresentation';
import { TangbaoPalette, TangbaoTokens, LIGHT_PALETTE, scaledTextSize } from '../../design/DesignTokens';

/**
 * A read-only settings card. It deliberately contains no provider, price, or
 * credential concepts: the app only reports local completed-response tokens.
 */
@Component
export struct UsageSummaryCard {
  @Prop summary: TokenUsageSummary = emptyTokenUsageSummary();
  @Prop loading: boolean = false;
  @Prop unavailableMessage: string = '';
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;

  @Builder
  private modelUsage(row: UsageDisplayRow): void {
    Column({ space: TangbaoTokens.space.xs }) {
      Text(row.modelName)
        .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette.textPrimary)
      Text(row.successfulRequests)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .fontColor(this.palette.textSecondary)
      Text(row.inputTokens + ' · ' + row.outputTokens)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .fontColor(this.palette.textSecondary)
      Text(row.totalTokens + ' tokens')
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .fontColor(this.palette.primary)
    }
    .width('100%')
    .padding(TangbaoTokens.space.md)
    .backgroundColor(this.palette.surfaceMuted)
    .borderRadius(TangbaoTokens.radius.chip)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: TangbaoTokens.space.md }) {
      Column({ space: TangbaoTokens.space.xs }) {
        Text('本地用量')
          .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette.textPrimary)
        Text('只统计已完成回答返回的 token；不估算费用。')
          .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
          .fontColor(this.palette.textSecondary)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      if (this.loading) {
        Row({ space: TangbaoTokens.space.sm }) {
          LoadingProgress().width(18).height(18).color(this.palette.primary)
          Text('正在汇总本地记录…')
            .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
        }
        .height(TangbaoTokens.control.minimumTouchTarget)
      } else if (this.unavailableMessage.length > 0) {
        Text(this.unavailableMessage)
          .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
          .fontColor(this.palette.accent)
      } else {
        this.modelUsage(usageDisplayRows(this.summary)[0])
        this.modelUsage(usageDisplayRows(this.summary)[1])
        this.modelUsage(usageDisplayRows(this.summary)[2])
      }
    }
    .width('100%')
    .padding(TangbaoTokens.space.lg)
    .backgroundColor(this.palette.surface)
    .border({ width: 1, color: this.palette.outline })
    .borderRadius(TangbaoTokens.radius.card)
    .alignItems(HorizontalAlign.Start)
  }
}
