import {
  answerDetails,
  AssistantImageAttachment,
  ChatFailureAction,
  markdownRenderPlan,
  canRestartMessage,
  ThoughtProgressItem
} from '../../application/chat/ChatUiContracts';
import { TangbaoPalette, TangbaoTokens, scaledTextSize } from '../../design/DesignTokens';
import { ChatMessage } from '../../domain/chat/ChatEntities';
import { CJMarkdown, MarkdownConfiguration, MarkdownPlugin } from '@cangjie-tpc/markdown_hybrid';
import { ReasoningSummary } from './ReasoningSummary';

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
  /** A terminal-only, application-projected direct image resource list. */
  @Prop imageAttachments: Array<AssistantImageAttachment> = [];
  /** A typed projection assembled in the application layer, never relay/provider payload. */
  @Prop progressTimeline: Array<ThoughtProgressItem> = [];
  @Prop retryableFailure: boolean = false;
  @Prop failureMessage: string = '';
  @Prop failureAction: ChatFailureAction = 'none';
  @BuilderParam onCopy: (text: string) => void = this.noopCopy;
  @BuilderParam onOpenLink: (url: string) => void = this.noopLink;
  @BuilderParam onRestart: (messageId: string) => void = this.noopRestart;
  @BuilderParam onSettings: () => void = this.noopSettings;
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

  @Builder
  private noopSettings(): void {}

  private markdownContent(): string {
    return markdownRenderPlan(this.message).content;
  }

  private inputEnded(): boolean {
    return markdownRenderPlan(this.message).isInputEnded;
  }

  private incremental(): boolean {
    return markdownRenderPlan(this.message).incrementalAnalysis;
  }

  private plainTextWhileStreaming(): boolean {
    return markdownRenderPlan(this.message).plainTextWhileStreaming;
  }

  /** ArkUI applies fp scaling itself; avoid multiplying the linked scale again. */
  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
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

  private assistantModelName(): string {
    if (this.message.modelKind === 'sol') return 'gpt-5.6-sol';
    if (this.message.modelKind === 'terra') return 'gpt-5.6-terra';
    return 'grok-4.5';
  }

  /**
   * Markdown images stay disabled in CJMarkdown. The only rendered images are
   * the separately validated attachment projection, so page/social URLs cannot
   * accidentally become executable remote image content.
   */
  @Builder
  private assistantImages(): void {
    if (this.imageAttachments.length > 0) {
      Column({ space: TangbaoTokens.space.xs }) {
        ForEach(this.imageAttachments, (attachment: AssistantImageAttachment): void => {
          Image(attachment.url)
            .width(260)
            .height(184)
            .objectFit(ImageFit.Contain)
            .backgroundColor(this.palette.surfaceMuted)
            .border({ width: 1, color: this.palette.outline })
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('回答图片：' + attachment.alt)
        }, (attachment: AssistantImageAttachment): string => attachment.id)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  private brandMark(): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(18)
        .height(18)
        .backgroundColor(this.palette.primary)
        .borderRadius(6)
      Path()
        .width(10)
        .height(10)
        .commands('M1.2 1.2 H8.8 V8.8 H1.2 Z M3 3.4 H7 M3 5.8 H5.7')
        .fillOpacity(0)
        .stroke('#FFFFFF')
        .strokeWidth(1.1)
    }
    .width(18)
    .height(18)
  }

  @Builder
  private assistantIdentity(): void {
    Row({ space: TangbaoTokens.space.xs }) {
      this.brandMark()
      Text('糖包')
        .fontSize(this.textSize(13))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette.textPrimary)
        .maxFontScale(1.6)
      Text(this.assistantModelName())
        .fontSize(this.textSize(11))
        .fontColor(this.palette.textSecondary)
        .maxFontScale(1.6)
    }
    .height(24)
    .alignItems(VerticalAlign.Center)
    .accessibilityText('助手糖包，' + this.assistantModelName())
  }

  @Builder
  private quietAction(label: string, accessibilityLabel: string, action: () => void): void {
    Button(label)
      .height(TangbaoTokens.control.compactTouchTarget)
      .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
      .backgroundColor(Color.Transparent)
      .fontColor(this.palette.textSecondary)
      .fontSize(this.textSize(TangbaoTokens.type.caption))
      .borderRadius(TangbaoTokens.radius.chip)
      .accessibilityText(accessibilityLabel)
      .onClick(action)
  }

  @Builder
  private failureStatus(): void {
    Row({ space: TangbaoTokens.space.sm }) {
      Row()
        .width(8)
        .height(8)
        .backgroundColor(this.palette.accent)
        .borderRadius(TangbaoTokens.radius.pill)
      Text(this.failureMessage)
        .layoutWeight(1)
        .fontSize(this.textSize(TangbaoTokens.type.caption))
        .fontColor(this.palette.accent)
        .lineHeight(20)
        .maxFontScale(2)
        .accessibilityText(this.failureMessage)
      if (this.failureAction === 'retry') {
        this.quietAction('重试', '重试回答', (): void => { this.onRestart(this.message.id); })
      } else if (this.failureAction === 'settings') {
        this.quietAction('去设置', '前往设置检查配置', (): void => { this.onSettings(); })
      }
    }
    .width('100%')
    .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.xs })
    // The approved failure state is a restrained berry strip, distinct from the lavender composer.
    .backgroundColor('#FFF1F4')
    .borderRadius(TangbaoTokens.radius.chip)
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column({ space: TangbaoTokens.space.sm }) {
      this.assistantIdentity()

      if (this.markdownContent().length > 0) {
        if (this.plainTextWhileStreaming()) {
          Text(this.markdownContent())
            .width('100%')
            .fontSize(this.textSize(TangbaoTokens.type.body))
            .fontColor(this.palette.textPrimary)
            .lineHeight(25)
            .maxFontScale(2)
            .accessibilityText('助手回答')
        } else {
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
        }
      }

      this.assistantImages()

      if (this.progressTimeline.length > 0) {
        ReasoningSummary({
          timeline: this.progressTimeline,
          active: this.isActive,
          palette: this.palette,
          systemFontScale: this.systemFontScale,
          reducedMotion: this.reducedMotion
        })
      }

      if (this.failureMessage.length > 0) {
        this.failureStatus()
      }

      if (this.message.text.length > 0 ||
        (canRestartMessage(this.message, this.retryableFailure) && this.failureAction !== 'retry' &&
          this.failureAction !== 'settings')) {
        Row({ space: TangbaoTokens.space.xs }) {
          if (this.message.text.length > 0) {
            this.quietAction('复制', '复制回答', (): void => { this.onCopy(this.message.text); })
          }
          if (canRestartMessage(this.message, this.retryableFailure) && this.failureAction !== 'settings') {
            this.quietAction(this.message.status === 'failed' ? '重试' : '重新生成',
              this.message.status === 'failed' ? '重试回答' : '重新生成回答',
              (): void => { this.onRestart(this.message.id); })
          }
          if (this.message.text.length > 0) {
            this.quietAction(this.detailsVisible ? '收起详情' : '详情',
              this.detailsVisible ? '收起回答详情' : '显示回答详情',
              (): void => { this.detailsVisible = !this.detailsVisible; })
          }
        }
        .width('100%')
      }

      if (this.detailsVisible) {
        Text(answerDetails(this.message))
          .width('100%')
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontColor(this.palette.textSecondary)
          .lineHeight(20)
          .maxFontScale(2)
          .accessibilityText('回答详情，' + answerDetails(this.message))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
