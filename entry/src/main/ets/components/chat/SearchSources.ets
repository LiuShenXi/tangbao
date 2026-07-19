import { searchSourceDisplayItems, searchSourceSummary, SearchSourceDisplayItem } from '../../application/chat/SearchSourcePresentation';
import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { SearchSource } from '../../domain/chat/ChatEntities';

/**
 * Independent, compact citation list. Callers provide only typed sources and
 * an already platform-adapted opener; this component never opens a raw URL.
 */
@Component
export struct SearchSources {
  @Prop sources: Array<SearchSource> = [];
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @BuilderParam onOpenSource: (url: string) => void = this.noopOpen;
  @State expanded: boolean = false;

  @Builder
  private noopOpen(_url: string): void {}

  private items(): Array<SearchSourceDisplayItem> {
    return searchSourceDisplayItems(this.sources);
  }

  build() {
    Column() {
      if (this.items().length > 0) {
      Column({ space: TangbaoTokens.space.xs }) {
        Button(searchSourceSummary(this.sources))
          .height(36)
          .backgroundColor(this.palette.primarySoft)
          .fontColor(this.palette.primary)
          .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText(this.expanded ? '收起回答来源' : '展开回答来源')
          .onClick((): void => { this.expanded = !this.expanded; })
        if (this.expanded) {
          ForEach(this.items(), (source: SearchSourceDisplayItem): void => {
            Button() {
              Column({ space: 2 }) {
                Text(source.title)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
                  .fontColor(this.palette.textPrimary)
                Text(source.domain)
                  .fontSize(scaledTextSize(11, this.systemFontScale))
                  .fontColor(this.palette.textSecondary)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(TangbaoTokens.space.sm)
            .backgroundColor(this.palette.surfaceMuted)
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('打开来源：' + source.title + '，' + source.domain)
            .onClick((): void => { this.onOpenSource(source.url); })
          }, (source: SearchSourceDisplayItem): string => source.id)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
