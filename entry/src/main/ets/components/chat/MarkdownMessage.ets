import { answerDetails, markdownRenderPlan, canRestartMessage } from '../../application/chat/ChatUiContracts';
import { SugarWrapperRibbon } from '../common/SugarWrapperRibbon';
import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { ChatMessage } from '../../domain/chat/ChatEntities';
import { CJMarkdown, MarkdownConfiguration, MarkdownPlugin } from '@cangjie-tpc/markdown_hybrid';

/** One answer bubble. The Markdown dependency is intentionally constrained to safe text features. */
@Component
export struct MarkdownMessage {
  @Prop message: ChatMessage = {
    id: '', sessionId: '', role: 'assistant', text: '', status: 'pending', createdAt: 0, updatedAt: 0
  };
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Prop reducedMotion: boolean = false;
  @Prop isActive: boolean = false;
  @Prop activeStatus: string = '';
  @BuilderParam onCopy: (text: string) => void = this.noopCopy;
  @BuilderParam onOpenLink: (url: string) => void = this.noopLink;
  @BuilderParam onRestart: (messageId: string) => void = this.noopRestart;
  @State detailsVisible: boolean = false;

  private markdownConfig(): MarkdownConfiguration {
    const config = new MarkdownConfiguration();
    config.setLinkCallback((url: string): void => this.onOpenLink(url));
    config.setTextCopyCallback((text: string): void => this.onCopy(text));
    config.setCodeCopyCallback((code: string): void => this.onCopy(code));
    return config;
  }

  @Builder
  private noopCopy(_text: string): void {}

  @Builder
  private noopLink(_url: string): void {}

  @Builder
  private noopRestart(_messageId: string): void {}

  private markdownContent(): string {
    return markdownRenderPlan(this.message).content;
  }

  private inputEnded(): boolean {
    return markdownRenderPlan(this.message).isInputEnded;
  }

  private incremental(): boolean {
    return markdownRenderPlan(this.message).incrementalAnalysis;
  }

  private safePlugin(): MarkdownPlugin {
    const plugin = new MarkdownPlugin();
    plugin.setIsTablePlugin(true);
    plugin.setIsStrikethroughPlugin(true);
    plugin.setIsLinkifyPlugin(true, []);
    plugin.setIsHtmlPlugin(false);
    plugin.setIsLatexMathPlugin(false);
    plugin.setIsBlockAudioPlugin(false);
    plugin.setIsBlockVideoPlugin(false);
    plugin.setIsImageStylePlugin(false);
    plugin.setIsImageSlidePlugin(false);
    plugin.setIsImageCollectPlugin(false);
    plugin.setIsImageTextMixPlugin(false);
    plugin.setIsCodeListPlugin(false);
    plugin.setIsFootnotePlugin(false);
    plugin.setIsTocPlugin(false);
    plugin.setIsTaskListPlugin(false);
    return plugin;
  }

  build() {
    Column({ space: TangbaoTokens.space.sm }) {
      if (this.isActive) {
        SugarWrapperRibbon({ palette: this.palette, reducedMotion: this.reducedMotion });
        if (this.activeStatus.length > 0) {
          Text(this.activeStatus)
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
            .accessibilityText(this.activeStatus)
        }
      }

      if (this.markdownContent().length > 0) {
        CJMarkdown({
          content: this.markdownContent(),
          isInputEnded: this.inputEnded(),
          incrementalAnalysis: this.incremental(),
          config: this.markdownConfig(),
          plugin: this.safePlugin(),
          useCangjieComponent: true
        })
          .width('100%')
          .accessibilityText('助手回答')
      } else if (this.isActive && this.activeStatus.length === 0) {
        Text('正在生成')
          .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
          .fontColor(this.palette.textSecondary)
      }

      if (this.message.text.length > 0 || canRestartMessage(this.message)) {
        Row({ space: TangbaoTokens.space.xs }) {
          if (this.message.text.length > 0) {
            Button('复制')
              .height(40)
              .backgroundColor(this.palette.surfaceMuted)
              .fontColor(this.palette.primary)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText('复制回答')
              .onClick((): void => { this.onCopy(this.message.text); })
          }
          if (canRestartMessage(this.message)) {
            Button(this.message.status === 'completed' ? '重新生成' : '重试')
              .height(40)
              .backgroundColor(this.palette.surfaceMuted)
              .fontColor(this.palette.primary)
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText(this.message.status === 'completed' ? '重新生成回答' : '重试回答')
              .onClick((): void => { this.onRestart(this.message.id); })
          }
          Button(this.detailsVisible ? '收起详情' : '详情')
            .height(40)
            .backgroundColor(this.palette.surfaceMuted)
            .fontColor(this.palette.textSecondary)
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText(this.detailsVisible ? '收起回答详情' : '显示回答详情')
            .onClick((): void => { this.detailsVisible = !this.detailsVisible; })
        }
        .width('100%')
      }

      if (this.detailsVisible) {
        Text(answerDetails(this.message))
          .width('100%')
          .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
          .fontColor(this.palette.textSecondary)
          .lineHeight(20)
          .maxFontScale(2)
          .accessibilityText('回答详情，' + answerDetails(this.message))
      }
    }
    .width('100%')
    .padding(TangbaoTokens.space.lg)
    .backgroundColor(this.palette.surface)
    .borderRadius(TangbaoTokens.radius.card)
    .border({ width: 1, color: this.palette.outline })
    .alignItems(HorizontalAlign.Start)
  }
}
