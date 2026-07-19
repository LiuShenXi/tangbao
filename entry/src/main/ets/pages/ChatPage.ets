import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { ChatOrchestrator, ChatViewState } from '../application/chat/ChatOrchestrator';
import {
  CHAT_SUGGESTIONS,
  composerMediaNotice,
  displayModel,
  generationStatus,
  genericChatError,
  searchFallbackNotice,
  sourcesForMessage,
  shouldAutoScroll,
  sortedSessions,
  unreadMessageIncrement
} from '../application/chat/ChatUiContracts';
import { MediaAcquisitionResult } from '../application/media/MediaAcquisitionService';
import { getChatPageService } from '../application/configuration/ApplicationRuntime';
import { ChatPlatformAdapter } from '../components/chat/ChatPlatformAdapter';
import { AttachmentPreviewItem, AttachmentStrip } from '../components/chat/AttachmentStrip';
import { ChatMessageDataSource } from '../components/chat/ChatMessageDataSource';
import { MarkdownMessage } from '../components/chat/MarkdownMessage';
import { SessionDrawer } from '../components/chat/SessionDrawer';
import { SearchSources } from '../components/chat/SearchSources';
import { AppRoute, scaledTextSize, TangbaoPalette, TangbaoTokens } from '../design/DesignTokens';
import { ChatMessage, ChatSession, NormalizedImage, SearchSource } from '../domain/chat/ChatEntities';
import { ModelKind, ReasoningEffort } from '../domain/model/ModelProfile';
import { RequestPhase } from '../domain/request/RequestState';

function emptyChatViewState(): ChatViewState {
  return {
    messages: [],
    request: { phase: 'idle', text: '', sources: [] },
    messageSources: [],
    contextTruncated: false
  };
}

/** Production coordinator: it subscribes to the safe runtime projection and never reads a repository or credential. */
@Component
export struct ChatPage {
  @Prop palette: TangbaoPalette = {
    background: '#F7F7FB', surface: '#FFFFFF', surfaceMuted: '#EEEDF8', primary: '#7667F2',
    primarySoft: '#E8E5FF', accent: '#F06B86', textPrimary: '#202230', textSecondary: '#74788C',
    outline: '#DEDFE8', ribbon: '#B8B0FF'
  };
  @Prop systemFontScale: number = 1;
  @Prop reducedMotion: boolean = false;
  @Link currentRoute: AppRoute;
  @State draft: string = '';
  @State drawerVisible: boolean = false;
  @State sessions: Array<ChatSession> = [];
  @State currentSessionId: string = '';
  @State selectedModel: ModelKind = 'terra';
  @State selectedEffort: ReasoningEffort = 'medium';
  @State requestPhase: RequestPhase = 'idle';
  @State contextTruncated: boolean = false;
  @State genericErrorVisible: boolean = false;
  @State messageCount: number = 0;
  @State activeAssistantId: string = '';
  @State unreadMessageCount: number = 0;
  @State draftAttachments: Array<NormalizedImage> = [];
  @State messageSources: Array<SearchSource> = [];
  @State mediaNotice: string = '';
  private readonly messageDataSource: ChatMessageDataSource = new ChatMessageDataSource();
  private readonly messageScroller: Scroller = new Scroller();
  private stopSubscription: (() => void) | undefined = undefined;
  private viewState: ChatViewState = emptyChatViewState();
  private pinnedToBottom: boolean = true;
  private userJustSent: boolean = false;

  aboutToAppear(): void {
    const runtime = this.runtime();
    if (runtime === undefined) {
      this.genericErrorVisible = true;
      return;
    }
    this.stopSubscription = runtime.subscribe((state: ChatViewState): void => this.applyViewState(state));
    this.draftAttachments = runtime.listDraftAttachments();
    if (runtime.getSnapshot().selection === undefined) {
      this.runPageAction(runtime.startNewSession());
    }
    this.runPageAction(this.refreshSessions());
  }

  aboutToDisappear(): void {
    if (this.stopSubscription !== undefined) {
      this.stopSubscription();
      this.stopSubscription = undefined;
    }
  }

  private runtime(): ChatOrchestrator | undefined {
    return getChatPageService();
  }

  /** UI callbacks surface runtime failures instead of dropping rejected promises. */
  private runPageAction(action: Promise<void>): void {
    void action.catch((): void => {
      this.genericErrorVisible = true;
    });
  }

  private isGenerating(): boolean {
    return this.requestPhase === 'preparing' || this.requestPhase === 'thinking' ||
      this.requestPhase === 'searching' || this.requestPhase === 'streaming';
  }

  private applyViewState(next: ChatViewState): void {
    const beforeSessionId = this.currentSessionId;
    const change = this.messageDataSource.sync(next.messages);
    this.viewState = next;
    this.currentSessionId = next.session?.id ?? '';
    this.selectedModel = next.selection?.profile.kind ?? this.selectedModel;
    this.selectedEffort = next.selection?.effort ?? this.selectedEffort;
    this.requestPhase = next.request.phase;
    this.contextTruncated = next.contextTruncated;
    this.messageSources = next.messageSources;
    this.messageCount = next.messages.length;
    this.activeAssistantId = this.findLastAssistantId(next.messages);
    this.genericErrorVisible = next.request.phase === 'failed' || next.request.phase === 'interrupted';
    if (shouldAutoScroll(this.pinnedToBottom, this.userJustSent, change)) {
      this.scrollToBottom();
      this.unreadMessageCount = 0;
    } else {
      this.unreadMessageCount += unreadMessageIncrement(this.pinnedToBottom, change);
    }
    this.userJustSent = false;
    if (beforeSessionId !== this.currentSessionId) {
      this.runPageAction(this.refreshSessions());
    }
  }

  private findLastAssistantId(messages: Array<ChatMessage>): string {
    for (let index = messages.length - 1; index >= 0; index -= 1) {
      if (messages[index].role === 'assistant') {
        return messages[index].id;
      }
    }
    return '';
  }

  private scrollToBottom(): void {
    setTimeout((): void => this.messageScroller.scrollEdge(Edge.Bottom), 0);
  }

  private platform(): ChatPlatformAdapter | undefined {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      return new ChatPlatformAdapter(context, (message: string): void => {
        this.getUIContext().getPromptAction().showToast({ message: message });
      });
    } catch (_) {
      return undefined;
    }
  }

  private copy(text: string): void {
    const platform = this.platform();
    if (platform === undefined) {
      return;
    }
    platform.copy(text);
  }

  private openLink(url: string): void {
    const platform = this.platform();
    if (platform === undefined) {
      return;
    }
    platform.openLink(url);
  }

  private attachmentPreviews(): Array<AttachmentPreviewItem> {
    const result: Array<AttachmentPreviewItem> = [];
    for (let index = 0; index < this.draftAttachments.length; index += 1) {
      const attachment = this.draftAttachments[index];
      const source = this.thumbnailUri(attachment);
      if (source.length > 0) {
        result.push({
          id: attachment.id,
          thumbnailUri: source,
          description: '已添加图片 ' + (index + 1).toString()
        });
      }
    }
    return result;
  }

  private thumbnailUri(attachment: NormalizedImage): string {
    try {
      const context = this.getUIContext().getHostContext() as common.Context;
      const path = attachment.thumbnailPath === undefined ? attachment.normalizedPath : attachment.thumbnailPath;
      return fileUri.getUriFromPath(context.filesDir + '/' + path);
    } catch (_) {
      return '';
    }
  }

  private async addPhotos(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    const result = await runtime.addDraftPhotos();
    this.applyMediaResult(runtime, result);
  }

  private async addCameraPhoto(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    const result = await runtime.addDraftCameraPhoto();
    this.applyMediaResult(runtime, result);
  }

  private applyMediaResult(runtime: ChatOrchestrator, result: MediaAcquisitionResult): void {
    this.draftAttachments = runtime.listDraftAttachments();
    this.mediaNotice = composerMediaNotice(result.kind);
    if (this.mediaNotice.length > 0) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: this.mediaNotice });
      } catch (_) {}
    }
  }

  private async removeDraftAttachment(attachmentId: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (!await runtime.removeDraftAttachment(attachmentId)) {
      this.genericErrorVisible = true;
      return;
    }
    this.draftAttachments = runtime.listDraftAttachments();
    this.mediaNotice = '';
  }

  private async refreshSessions(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined) {
      return;
    }
    this.sessions = sortedSessions(await runtime.listSessions());
  }

  private async newChat(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    await runtime.startNewSession();
    this.draft = '';
    this.draftAttachments = [];
    this.mediaNotice = '';
    this.unreadMessageCount = 0;
    await this.refreshSessions();
  }

  private async openSession(sessionId: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (await runtime.openSession(sessionId)) {
      this.draftAttachments = [];
      this.mediaNotice = '';
      this.unreadMessageCount = 0;
      this.scrollToBottom();
    }
  }

  private async renameSession(sessionId: string, title: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (await runtime.renameSession(sessionId, title)) {
      await this.refreshSessions();
    }
  }

  private async deleteSession(sessionId: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (await runtime.deleteSession(sessionId)) {
      await this.refreshSessions();
    }
  }

  private async chooseModel(modelKind: ModelKind): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined) {
      return;
    }
    await runtime.selectModel({ modelKind: modelKind });
  }

  private async chooseEffort(effort: ReasoningEffort): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined) {
      return;
    }
    await runtime.selectModel({ modelKind: this.selectedModel, effort: effort });
  }

  private async sendOrStop(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined) {
      this.genericErrorVisible = true;
      return;
    }
    if (this.isGenerating()) {
      await runtime.stop();
      return;
    }
    const text = this.draft.trim();
    if (text.length === 0 && this.draftAttachments.length === 0) {
      return;
    }
    // The runtime publishes before send() resolves, so arm this before the
    // call to keep an explicitly sent turn pinned even after reading history.
    this.userJustSent = true;
    try {
      const accepted = await runtime.send({
        text: text,
        modelKind: this.selectedModel,
        effort: this.selectedEffort
      });
      if (accepted) {
        this.draft = '';
        this.draftAttachments = [];
        this.mediaNotice = '';
      } else {
        this.userJustSent = false;
        this.draftAttachments = runtime.listDraftAttachments();
        this.genericErrorVisible = true;
      }
    } catch (_) {
      this.userJustSent = false;
      this.genericErrorVisible = true;
    }
  }

  private async restartAssistant(messageId: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (!await runtime.restartAssistant(messageId)) {
      this.genericErrorVisible = true;
    }
  }

  @Builder
  private effortSelector(): void {
    Row({ space: TangbaoTokens.space.xs }) {
      Button('标准')
        .height(40)
        .backgroundColor(this.selectedEffort === 'medium' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText('思考强度，标准')
        .onClick((): void => { this.runPageAction(this.chooseEffort('medium')); })
      Button('深入')
        .height(40)
        .backgroundColor(this.selectedEffort === 'high' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText('思考强度，深入')
        .onClick((): void => { this.runPageAction(this.chooseEffort('high')); })
      Button('最高')
        .height(40)
        .backgroundColor(this.selectedEffort === 'xhigh' ? this.palette.primarySoft : this.palette.surfaceMuted)
        .fontColor(this.palette.primary)
        .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
        .borderRadius(TangbaoTokens.radius.chip)
        .accessibilityText('思考强度，最高')
        .onClick((): void => { this.runPageAction(this.chooseEffort('xhigh')); })
    }
    .width('100%')
  }

  @Builder
  private suggestionCards(): void {
    Column({ space: TangbaoTokens.space.sm }) {
      Text('从一个想法开始')
        .fontSize(scaledTextSize(TangbaoTokens.type.title, this.systemFontScale))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette.textPrimary)
      Text('选择建议会填入输入框，你可以继续修改后再发送。')
        .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
        .fontColor(this.palette.textSecondary)
        .lineHeight(24)
      ForEach(CHAT_SUGGESTIONS, (suggestion: string): void => {
        Button(suggestion)
          .width('100%')
          .height(52)
          .backgroundColor(this.palette.surface)
          .fontColor(this.palette.textPrimary)
          .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
          .borderRadius(TangbaoTokens.radius.card)
          .accessibilityText('填入建议，' + suggestion)
          .onClick((): void => { this.draft = suggestion; })
      }, (suggestion: string): string => suggestion)
    }
    .width('100%')
    .padding(TangbaoTokens.space.xl)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private messageRow(message: ChatMessage): void {
    if (message.role === 'user') {
      Row() {
        Blank()
        Text(message.text)
          .padding(TangbaoTokens.space.lg)
          .backgroundColor(this.palette.primary)
          .fontColor('#FFFFFF')
          .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
          .lineHeight(24)
          .maxFontScale(2)
          .borderRadius(TangbaoTokens.radius.card)
          .accessibilityText('我的消息，' + message.text)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    } else {
      Column({ space: TangbaoTokens.space.sm }) {
        MarkdownMessage({
          message: message,
          palette: this.palette,
          systemFontScale: this.systemFontScale,
          reducedMotion: this.reducedMotion,
          isActive: this.isGenerating() && message.id === this.activeAssistantId,
          activeStatus: this.isGenerating() && message.id === this.activeAssistantId ? generationStatus(this.requestPhase) : '',
          onCopy: (text: string): void => { this.copy(text); },
          onOpenLink: (url: string): void => { this.openLink(url); },
          onRestart: (messageId: string): void => { this.runPageAction(this.restartAssistant(messageId)); }
        })
        SearchSources({
          sources: sourcesForMessage(this.messageSources, message.id),
          palette: this.palette,
          systemFontScale: this.systemFontScale,
          onOpenSource: (url: string): void => { this.openLink(url); }
        })
        if (message.id === this.activeAssistantId && searchFallbackNotice(this.viewState.request.searchUnavailable).length > 0) {
          Text(searchFallbackNotice(this.viewState.request.searchUnavailable))
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
            .accessibilityText(searchFallbackNotice(this.viewState.request.searchUnavailable))
        }
      }
      .width('100%')
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: TangbaoTokens.space.sm }) {
        Row({ space: TangbaoTokens.space.sm }) {
          Button('会话')
            .height(48)
            .backgroundColor(this.palette.surfaceMuted)
            .fontColor(this.palette.primary)
            .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('打开会话抽屉')
            .onClick((): void => {
              this.drawerVisible = true;
              this.runPageAction(this.refreshSessions());
            })
          Button(displayModel(this.selectedModel))
            .layoutWeight(1)
            .height(48)
            .backgroundColor(this.palette.surfaceMuted)
            .fontColor(this.palette.textPrimary)
            .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('当前模型，' + displayModel(this.selectedModel))
            .bindMenu([
              { value: 'Terra · 日常', action: (): void => { this.runPageAction(this.chooseModel('terra')); } },
              { value: 'Sol · 强力', action: (): void => { this.runPageAction(this.chooseModel('sol')); } }
            ])
          Button('新建')
            .height(48)
            .enabled(!this.isGenerating())
            .backgroundColor(this.palette.primary)
            .fontColor('#FFFFFF')
            .fontSize(scaledTextSize(TangbaoTokens.type.label, this.systemFontScale))
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('新建对话')
            .onClick((): void => { this.runPageAction(this.newChat()); })
        }
        .width('100%')
        .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg, top: TangbaoTokens.space.sm })

        if (this.contextTruncated) {
          Text('本次请求仅携带最近 12 轮文字对话。')
            .width('100%')
            .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg })
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.textSecondary)
            .accessibilityText('本次请求仅携带最近 12 轮文字对话')
        }

        if (this.messageCount === 0) {
          this.suggestionCards()
          Blank()
        } else {
          List({ space: TangbaoTokens.space.md, scroller: this.messageScroller }) {
            LazyForEach(this.messageDataSource, (message: ChatMessage): void => {
              ListItem() {
                this.messageRow(message)
              }
            }, (message: ChatMessage): string => this.messageDataSource.stableId(message))
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg })
          .stackFromEnd(true)
          .cachedCount(12)
          .maintainVisibleContentPosition(true)
          .onScroll((): void => { this.pinnedToBottom = false; })
          .onReachEnd((): void => {
            this.pinnedToBottom = true;
            this.unreadMessageCount = 0;
          })
        }

        if (this.unreadMessageCount > 0) {
          Button('有新消息')
            .alignSelf(ItemAlign.Center)
            .height(40)
            .backgroundColor(this.palette.primary)
            .fontColor('#FFFFFF')
            .borderRadius(TangbaoTokens.radius.chip)
            .accessibilityText('有新消息，跳转到底部')
            .onClick((): void => {
              this.pinnedToBottom = true;
              this.unreadMessageCount = 0;
              this.scrollToBottom();
            })
        }

        if (this.genericErrorVisible) {
          Text(genericChatError())
            .width('100%')
            .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg })
            .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
            .fontColor(this.palette.accent)
            .accessibilityText(genericChatError())
        }

        Column({ space: TangbaoTokens.space.sm }) {
          this.effortSelector()
          AttachmentStrip({
            items: this.attachmentPreviews(),
            palette: this.palette,
            systemFontScale: this.systemFontScale,
            onRemove: (attachmentId: string): void => { this.runPageAction(this.removeDraftAttachment(attachmentId)); }
          })
          Row({ space: TangbaoTokens.space.sm }) {
            Button('图片')
              .height(40)
              .layoutWeight(1)
              .enabled(!this.isGenerating())
              .backgroundColor(this.palette.surfaceMuted)
              .fontColor(this.palette.primary)
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText('从相册添加图片')
              .onClick((): void => { this.runPageAction(this.addPhotos()); })
            Button('拍照')
              .height(40)
              .layoutWeight(1)
              .enabled(!this.isGenerating())
              .backgroundColor(this.palette.surfaceMuted)
              .fontColor(this.palette.primary)
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText('拍照并添加图片')
              .onClick((): void => { this.runPageAction(this.addCameraPhoto()); })
          }
          .width('100%')
          if (this.selectedEffort === 'xhigh') {
            Text('最高档响应更慢，可能显著增加额度消耗。')
              .fontSize(scaledTextSize(TangbaoTokens.type.caption, this.systemFontScale))
              .fontColor(this.palette.accent)
              .accessibilityText('最高档响应更慢，可能显著增加额度消耗')
          }
          Row({ space: TangbaoTokens.space.sm }) {
            TextArea({ text: this.draft, placeholder: '输入你的问题…' })
              .layoutWeight(1)
              .minLines(1)
              .maxLines(5)
              .maxLength(4000)
              .fontSize(scaledTextSize(TangbaoTokens.type.body, this.systemFontScale))
              .accessibilityText('聊天输入框')
              .onChange((value: string): void => { this.draft = value; })
            Button(this.isGenerating() ? '停止' : '发送')
              .width(64)
              .height(48)
              .enabled(this.isGenerating() || this.draft.trim().length > 0 || this.draftAttachments.length > 0)
              .backgroundColor(this.isGenerating() ? this.palette.accent : this.palette.primary)
              .fontColor('#FFFFFF')
              .borderRadius(TangbaoTokens.radius.card)
              .accessibilityText(this.isGenerating() ? '停止生成' : '发送消息')
              .onClick((): void => { this.runPageAction(this.sendOrStop()); })
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)
        }
        .width('100%')
        .padding(TangbaoTokens.space.lg)
        .backgroundColor(this.palette.surface)
        .border({ width: 1, color: this.palette.outline })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette.background)

      if (this.drawerVisible) {
        SessionDrawer({
          visible: this.$drawerVisible,
          sessions: this.sessions,
          currentSessionId: this.currentSessionId,
          palette: this.palette,
          systemFontScale: this.systemFontScale,
          managementEnabled: !this.isGenerating(),
          onNew: (): void => { this.runPageAction(this.newChat()); },
          onOpen: (sessionId: string): void => { this.runPageAction(this.openSession(sessionId)); },
          onRename: (sessionId: string, title: string): void => { this.runPageAction(this.renameSession(sessionId, title)); },
          onDelete: (sessionId: string): void => { this.runPageAction(this.deleteSession(sessionId)); },
          onSettings: (): void => { this.currentRoute = 'settings'; }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
