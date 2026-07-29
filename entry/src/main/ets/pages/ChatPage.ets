import { common } from '@kit.AbilityKit';
import { fileUri } from '@kit.CoreFileKit';
import { ChatOrchestrator, ChatViewState } from '../application/chat/ChatOrchestrator';
import {
  CHAT_SUGGESTIONS,
  ChatSuggestion,
  ChatSuggestionKind,
  ChatFailureAction,
  assistantImageAttachments,
  attachmentsForMessage,
  activitiesForMessage,
  chatFailureAction,
  chatErrorMessage,
  composerMediaNotice,
  deliveryStatus,
  displayModel,
  effortLabel,
  isLiveRequestPhase,
  modelIsAvailable,
  modelEffortLabel,
  searchFallbackNotice,
  shouldSurfaceSendRejection,
  sourcesForMessage,
  ThoughtProgressItem,
  thoughtProgressTimeline,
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
import { AppRoute, LIGHT_PALETTE, scaledTextSize, TangbaoPalette, TangbaoTokens } from '../design/DesignTokens';
import { Attachment, ChatMessage, ChatSession, NormalizedImage, SearchSource, ToolActivity } from '../domain/chat/ChatEntities';
import { ModelKind, ReasoningEffort } from '../domain/model/ModelProfile';
import { RequestPhase } from '../domain/request/RequestState';

interface PopupVisibilityEvent {
  isVisible: boolean;
}

function emptyChatViewState(): ChatViewState {
  return {
    messages: [],
    request: { phase: 'idle', text: '', sources: [] },
    messageAttachments: [],
    messageSources: [],
    messageActivities: [],
    availableModelKinds: [],
    contextTruncated: false
  };
}

/** Production coordinator: it subscribes to the safe runtime projection and never reads a repository or credential. */
@Component
export struct ChatPage {
  @Prop palette: TangbaoPalette = LIGHT_PALETTE;
  @Prop systemFontScale: number = 1;
  @Prop reducedMotion: boolean = false;
  @Link currentRoute: AppRoute;
  @State draft: string = '';
  @State drawerVisible: boolean = false;
  @State sessions: Array<ChatSession> = [];
  @State currentSessionId: string = '';
  @State selectedModel: ModelKind = 'sol';
  @State availableModelKinds: Array<ModelKind> = [];
  @State selectedEffort: ReasoningEffort = 'medium';
  @State requestPhase: RequestPhase = 'idle';
  @State contextTruncated: boolean = false;
  @State errorMessage: string = '';
  @State messageCount: number = 0;
  @State activeAssistantId: string = '';
  @State latestFailureRetryable: boolean = false;
  @State latestFailureAction: ChatFailureAction = 'none';
  @State unreadMessageCount: number = 0;
  @State draftAttachments: Array<NormalizedImage> = [];
  @State messageAttachments: Array<Attachment> = [];
  @State messageSources: Array<SearchSource> = [];
  @State messageActivities: Array<ToolActivity> = [];
  @State mediaNotice: string = '';
  @State modelEffortMenuVisible: boolean = false;
  private readonly messageDataSource: ChatMessageDataSource = new ChatMessageDataSource();
  private readonly messageScroller: Scroller = new Scroller();
  private stopSubscription: (() => void) | undefined = undefined;
  private viewState: ChatViewState = emptyChatViewState();
  private pinnedToBottom: boolean = true;
  private userJustSent: boolean = false;

  aboutToAppear(): void {
    const runtime = this.runtime();
    if (runtime === undefined) {
      this.errorMessage = chatErrorMessage(undefined);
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
      this.errorMessage = chatErrorMessage(undefined);
    });
  }

  private isGenerating(): boolean {
    return isLiveRequestPhase(this.requestPhase);
  }

  private hasTerminalRequestFailure(): boolean {
    return this.requestPhase === 'failed' || this.requestPhase === 'interrupted';
  }

  /** ArkUI applies the system fp scale; do not multiply the linked scale a second time. */
  private textSize(baseSize: number): number {
    return scaledTextSize(baseSize, 1);
  }

  /** Board-derived shape icons avoid font-glyph clipping at large system text sizes. */
  @Builder
  private menuIcon(color: string): void {
    Column({ space: 3 }) {
      Row()
        .width(16)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
      Row()
        .width(16)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
      Row()
        .width(16)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
    }
      .width(16)
      .height(16)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private plusIcon(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(18)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
      Row()
        .width(2)
        .height(18)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
    }
    .width(22)
    .height(22)
  }

  @Builder
  private chevronDownIcon(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(8)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: 42 })
        .translate({ x: -3, y: 0 })
      Row()
        .width(8)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: -42 })
        .translate({ x: 3, y: 0 })
    }
    .width(18)
    .height(18)
  }

  @Builder
  private attachmentIcon(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(9)
        .height(17)
        .backgroundColor(Color.Transparent)
        .border({ width: 1.6, color: color })
        .borderRadius(5)
        .rotate({ angle: -40 })
        .translate({ x: -2, y: 2 })
      Row()
        .width(9)
        .height(17)
        .backgroundColor(Color.Transparent)
        .border({ width: 1.6, color: color })
        .borderRadius(5)
        .rotate({ angle: -40 })
        .translate({ x: 2, y: -2 })
    }
    .width(20)
    .height(20)
  }

  @Builder
  private sendIcon(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(17)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .translate({ x: -1, y: 0 })
      Row()
        .width(9)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: 45 })
        .translate({ x: 5, y: -3 })
      Row()
        .width(9)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: -45 })
        .translate({ x: 5, y: 3 })
    }
    .width(24)
    .height(24)
  }

  @Builder
  private stopIcon(color: string): void {
    Row()
      .width(12)
      .height(12)
      .backgroundColor(color)
      .borderRadius(2)
  }

  @Builder
  private closeIcon(color: string): void {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(18)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: 45 })
      Row()
        .width(18)
        .height(2)
        .backgroundColor(color)
        .borderRadius(TangbaoTokens.radius.pill)
        .rotate({ angle: -45 })
    }
    .width(20)
    .height(20)
  }

  private applyViewState(next: ChatViewState): void {
    const beforeSessionId = this.currentSessionId;
    const wasGenerating = this.isGenerating();
    // Send publishes the existing `preparing`/Stop state before its durable
    // placeholder is written. Do not attach that short preflight status to an
    // older completed assistant row.
    const nextActiveAssistantId = isLiveRequestPhase(next.request.phase)
      ? this.findStreamingAssistantId(next.messages)
      : this.findLastAssistantId(next.messages);
    const nextActiveStatus = isLiveRequestPhase(next.request.phase) && nextActiveAssistantId.length > 0
      ? deliveryStatus(next.request.phase, next.request.deliveryState)
      : '';
    const change = this.messageDataSource.sync(next.messages, nextActiveAssistantId, nextActiveStatus);
    this.viewState = next;
    this.currentSessionId = next.session?.id ?? '';
    this.selectedModel = next.selection?.profile.kind ?? this.selectedModel;
    this.availableModelKinds = next.availableModelKinds;
    this.selectedEffort = next.selection?.effort ?? this.selectedEffort;
    this.requestPhase = next.request.phase;
    this.contextTruncated = next.contextTruncated;
    this.messageAttachments = next.messageAttachments;
    this.messageSources = next.messageSources;
    this.messageActivities = next.messageActivities;
    this.messageCount = next.messages.length;
    this.activeAssistantId = nextActiveAssistantId;
    this.latestFailureRetryable = next.request.error?.retryable ?? false;
    this.latestFailureAction = chatFailureAction(next.request.error);
    this.errorMessage = next.request.phase === 'failed' || next.request.phase === 'interrupted' ?
      chatErrorMessage(next.request.error) : '';
    const terminalRendererSwap = wasGenerating && !this.isGenerating();
    if (shouldAutoScroll(this.pinnedToBottom, this.userJustSent, change, terminalRendererSwap)) {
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

  private findStreamingAssistantId(messages: Array<ChatMessage>): string {
    for (let index = messages.length - 1; index >= 0; index -= 1) {
      if (messages[index].role === 'assistant' && messages[index].status === 'streaming') {
        return messages[index].id;
      }
    }
    return '';
  }

  private progressTimelineFor(message: ChatMessage): Array<ThoughtProgressItem> {
    const active = this.isGenerating() && message.id === this.activeAssistantId;
    return thoughtProgressTimeline(
      activitiesForMessage(this.messageActivities, message.id),
      active ? this.requestPhase : 'idle',
      active,
      message.status === 'completed'
    );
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

  private sentAttachmentPreviews(messageId: string): Array<AttachmentPreviewItem> {
    const attachments = attachmentsForMessage(this.messageAttachments, messageId);
    const result: Array<AttachmentPreviewItem> = [];
    for (let index = 0; index < attachments.length; index += 1) {
      const source = this.thumbnailUri(attachments[index]);
      if (source.length > 0) {
        result.push({
          id: attachments[index].id,
          thumbnailUri: source,
          description: '我发送的图片 ' + (index + 1).toString()
        });
      }
    }
    return result;
  }

  private sentAttachmentGridWidth(messageId: string): number {
    return this.sentAttachmentPreviews(messageId).length === 1 ? 92 : 192;
  }

  private sentAttachmentGridHeight(messageId: string): number {
    return this.sentAttachmentPreviews(messageId).length > 2 ? 192 : 92;
  }

  @Builder
  private sentAttachmentGrid(messageId: string): void {
    if (this.sentAttachmentPreviews(messageId).length > 0) {
      Grid() {
        ForEach(this.sentAttachmentPreviews(messageId), (item: AttachmentPreviewItem): void => {
          GridItem() {
            Image(item.thumbnailUri)
              .width(92)
              .height(92)
              .objectFit(ImageFit.Cover)
              .backgroundColor(this.palette.surfaceMuted)
              .borderRadius(TangbaoTokens.radius.chip)
              .accessibilityText(item.description)
          }
        }, (item: AttachmentPreviewItem): string => item.id)
      }
      .width(this.sentAttachmentGridWidth(messageId))
      .height(this.sentAttachmentGridHeight(messageId))
      .columnsTemplate(this.sentAttachmentPreviews(messageId).length === 1 ? '1fr' : '1fr 1fr')
      .rowsGap(TangbaoTokens.space.xs)
      .columnsGap(TangbaoTokens.space.xs)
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
      this.errorMessage = chatErrorMessage(undefined);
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
    // The drawer is a best-effort projection. A transient repository refresh
    // must not turn a completed New Chat visual transition into a generic
    // "request could not be completed" error.
    try {
      this.sessions = sortedSessions(await runtime.listSessions());
    } catch (_) {}
  }

  private async newChat(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    // `startNewSession()` publishes its empty transcript synchronously. Clear
    // page-owned composer state in the same render turn rather than waiting
    // for draft disposal or an initial settings bootstrap to settle.
    this.draft = '';
    this.draftAttachments = [];
    this.mediaNotice = '';
    this.unreadMessageCount = 0;
    await runtime.startNewSession();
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

  private async chooseEffortFromPopup(effort: ReasoningEffort): Promise<void> {
    this.modelEffortMenuVisible = false;
    await this.chooseEffort(effort);
  }

  private async chooseModelFromPopup(modelKind: ModelKind): Promise<void> {
    this.modelEffortMenuVisible = false;
    await this.chooseModel(modelKind);
  }

  private async sendOrStop(): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined) {
      this.errorMessage = chatErrorMessage(undefined);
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
        const request = runtime.getSnapshot().request;
        if (shouldSurfaceSendRejection(request.phase, request.error)) {
          this.errorMessage = chatErrorMessage(request.error);
        }
      }
    } catch (_) {
      this.userJustSent = false;
      this.errorMessage = chatErrorMessage(undefined);
    }
  }

  private async restartAssistant(messageId: string): Promise<void> {
    const runtime = this.runtime();
    if (runtime === undefined || this.isGenerating()) {
      return;
    }
    if (!await runtime.restartAssistant(messageId)) {
      this.errorMessage = chatErrorMessage(undefined);
    }
  }

  @Builder
  private modelEffortSelector(): void {
    Button() {
      Row({ space: TangbaoTokens.space.xs }) {
        Text(modelEffortLabel(this.selectedModel, this.selectedEffort))
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontColor(this.palette.textPrimary)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .maxFontScale(1.35)
        this.chevronDownIcon(this.palette.textSecondary)
      }
      .width('100%')
      .height(34)
      .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
      .backgroundColor(this.palette.primarySoft)
      .border({ width: 0.5, color: this.palette.outline })
      .borderRadius(TangbaoTokens.radius.pill)
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)
    }
      .layoutWeight(1)
      .height(TangbaoTokens.control.minimumTouchTarget)
      .padding(0)
      .backgroundColor(Color.Transparent)
      .borderRadius(TangbaoTokens.radius.pill)
      .accessibilityText(modelEffortLabel(this.selectedModel, this.selectedEffort))
      .onClick((): void => { this.modelEffortMenuVisible = !this.modelEffortMenuVisible; })
      .bindPopup(this.modelEffortMenuVisible, {
        builder: this.modelEffortDropdown,
        placement: Placement.Bottom,
        offset: { x: 0, y: 4 },
        targetSpace: 4,
        enableArrow: false,
        popupColor: Color.Transparent,
        mask: false,
        onStateChange: (event: PopupVisibilityEvent): void => { this.modelEffortMenuVisible = event.isVisible; }
      })
  }

  @Builder
  private modelEffortDropdown(): void {
    Column({ space: 0 }) {
      Text('模型')
        .fontSize(this.textSize(10))
        .fontColor(this.palette.textSecondary)
        .maxFontScale(1.5)
        .padding({ left: TangbaoTokens.space.sm, top: TangbaoTokens.space.xs, bottom: 2 })
        .alignSelf(ItemAlign.Start)
        .accessibilityText('选择模型')

      if (modelIsAvailable(this.availableModelKinds, 'terra')) {
        Button() {
          Row() {
            Text(displayModel('terra'))
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .fontColor(this.selectedModel === 'terra' ? this.palette.primary : this.palette.textPrimary)
              .fontWeight(FontWeight.Medium)
              .maxFontScale(1.6)
          }
          .width('100%')
          .height(TangbaoTokens.control.compactTouchTarget)
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
          .backgroundColor(this.selectedModel === 'terra' ? this.palette.primarySoft : Color.Transparent)
          .borderRadius(9)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .accessibilityText(displayModel('terra'))
          .onClick((): void => { this.runPageAction(this.chooseModelFromPopup('terra')); })
      }

      if (modelIsAvailable(this.availableModelKinds, 'sol')) {
        Button() {
          Row() {
            Text(displayModel('sol'))
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .fontColor(this.selectedModel === 'sol' ? this.palette.primary : this.palette.textPrimary)
              .fontWeight(FontWeight.Medium)
              .maxFontScale(1.6)
          }
          .width('100%')
          .height(TangbaoTokens.control.compactTouchTarget)
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
          .backgroundColor(this.selectedModel === 'sol' ? this.palette.primarySoft : Color.Transparent)
          .borderRadius(9)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .accessibilityText(displayModel('sol'))
          .onClick((): void => { this.runPageAction(this.chooseModelFromPopup('sol')); })
      }

      if (modelIsAvailable(this.availableModelKinds, 'grok')) {
        Button() {
          Row() {
            Text(displayModel('grok'))
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .fontColor(this.selectedModel === 'grok' ? this.palette.primary : this.palette.textPrimary)
              .fontWeight(FontWeight.Medium)
              .maxFontScale(1.6)
          }
          .width('100%')
          .height(TangbaoTokens.control.compactTouchTarget)
          .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
          .backgroundColor(this.selectedModel === 'grok' ? this.palette.primarySoft : Color.Transparent)
          .borderRadius(9)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .accessibilityText(displayModel('grok'))
          .onClick((): void => { this.runPageAction(this.chooseModelFromPopup('grok')); })
      }

      Text('思考强度')
        .fontSize(this.textSize(10))
        .fontColor(this.palette.textSecondary)
        .maxFontScale(1.5)
        .padding({ left: TangbaoTokens.space.sm, top: TangbaoTokens.space.xs, bottom: 2 })
        .alignSelf(ItemAlign.Start)
        .accessibilityText('选择思考强度')

      Button() {
        Row() {
          Text('标准（推荐）')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.selectedEffort === 'medium' ? this.palette.primary : this.palette.textPrimary)
            .fontWeight(FontWeight.Medium)
            .maxFontScale(1.6)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
        .backgroundColor(this.selectedEffort === 'medium' ? this.palette.primarySoft : Color.Transparent)
        .borderRadius(9)
        .alignItems(VerticalAlign.Center)
      }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .accessibilityText('标准，推荐')
        .onClick((): void => { this.runPageAction(this.chooseEffortFromPopup('medium')); })

      Button() {
        Row() {
          Text('深入')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.selectedEffort === 'high' ? this.palette.primary : this.palette.textPrimary)
            .fontWeight(FontWeight.Medium)
            .maxFontScale(1.6)
          Blank()
          Text('更充分')
            .fontSize(this.textSize(11))
            .fontColor(this.palette.textSecondary)
            .maxFontScale(1.5)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
        .backgroundColor(this.selectedEffort === 'high' ? this.palette.primarySoft : Color.Transparent)
        .borderRadius(9)
        .alignItems(VerticalAlign.Center)
      }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .accessibilityText('深入')
        .onClick((): void => { this.runPageAction(this.chooseEffortFromPopup('high')); })

      Button() {
        Row() {
          Text('最高')
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.selectedEffort === 'xhigh' ? this.palette.primary : this.palette.textPrimary)
            .fontWeight(FontWeight.Medium)
            .maxFontScale(1.6)
          Blank()
          Text('更慢 · 消耗更多')
            .fontSize(this.textSize(11))
            .fontColor(this.palette.textSecondary)
            .maxFontScale(1.5)
        }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.sm })
        .backgroundColor(this.selectedEffort === 'xhigh' ? this.palette.primarySoft : Color.Transparent)
        .borderRadius(9)
      }
        .width('100%')
        .height(TangbaoTokens.control.compactTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(9)
        .accessibilityText('最高，响应更慢且消耗更多')
        .onClick((): void => { this.runPageAction(this.chooseEffortFromPopup('xhigh')); })
    }
    .width(216)
    .padding(TangbaoTokens.space.xs)
    .backgroundColor(this.palette.surface)
    .border({ width: 0.5, color: this.palette.outline })
    .borderRadius(TangbaoTokens.radius.chip)
  }

  @Builder
  private sugarWrapperMark(): void {
    Text('糖')
      .width(32)
      .height(32)
      .textAlign(TextAlign.Center)
      .fontSize(this.textSize(TangbaoTokens.type.caption))
      .fontWeight(FontWeight.Medium)
      .fontColor(this.palette.primary)
      .maxFontScale(1.5)
      .backgroundColor(this.palette.primarySoft)
      .borderRadius(TangbaoTokens.radius.chip)
  }

  private suggestionBadge(kind: ChatSuggestionKind): string {
    if (kind === 'image') {
      return '▧';
    }
    if (kind === 'search') {
      return '⌕';
    }
    if (kind === 'writing') {
      return '✎';
    }
    return '⇄';
  }

  @Builder
  private suggestionCard(suggestion: ChatSuggestion): void {
    Button() {
      Column({ space: TangbaoTokens.space.xs }) {
        Text(this.suggestionBadge(suggestion.kind))
          .width(24)
          .height(24)
          .textAlign(TextAlign.Center)
          .fontSize(this.textSize(11))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette.primary)
          .maxFontScale(1.5)
          .backgroundColor(this.palette.primarySoft)
          .borderRadius(TangbaoTokens.radius.chip)
        Text(suggestion.title)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontSize(this.textSize(TangbaoTokens.type.label))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette.textPrimary)
          .maxFontScale(1.5)
        Text(suggestion.detail)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontColor(this.palette.textSecondary)
          .maxFontScale(1.5)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .layoutWeight(1)
    .constraintSize({ minHeight: 96 })
    .padding(TangbaoTokens.space.sm)
    .backgroundColor(this.palette.surface)
    .border({ width: 0.5, color: this.palette.outline })
    .borderRadius(TangbaoTokens.radius.card)
    .accessibilityText('填入建议，' + suggestion.prompt)
    .onClick((): void => { this.draft = suggestion.prompt; })
  }

  @Builder
  private suggestionCards(): void {
    Column({ space: TangbaoTokens.space.sm }) {
      Row({ space: TangbaoTokens.space.sm }) {
        this.suggestionCard(CHAT_SUGGESTIONS[0])
        this.suggestionCard(CHAT_SUGGESTIONS[1])
      }
      .width('100%')
      Row({ space: TangbaoTokens.space.sm }) {
        this.suggestionCard(CHAT_SUGGESTIONS[2])
        this.suggestionCard(CHAT_SUGGESTIONS[3])
      }
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  private emptyChatHero(): void {
    Column({ space: TangbaoTokens.space.md }) {
      Row({ space: TangbaoTokens.space.sm }) {
        this.sugarWrapperMark()
        Text('糖包，今天想聊什么？')
          .fontSize(this.textSize(TangbaoTokens.type.title))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette.textPrimary)
          .maxFontScale(1.6)
      }
      .accessibilityText('糖包，开始新的对话')
      .alignItems(VerticalAlign.Center)
      Text('可以问问题、分析图片，或者一起理清一个想法。')
        .fontSize(this.textSize(TangbaoTokens.type.label))
        .fontColor(this.palette.textSecondary)
        .lineHeight(20)
        .maxLines(2)
      this.suggestionCards()
      Text('选择建议会填入输入框；也可以直接开始输入。')
        .fontSize(this.textSize(TangbaoTokens.type.caption))
        .fontColor(this.palette.textSecondary)
    }
    .width('100%')
    .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg, top: TangbaoTokens.space.lg })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private headerBar(): void {
    Row() {
      Button() {
        this.menuIcon(this.palette.textSecondary)
      }
        .width(TangbaoTokens.control.minimumTouchTarget)
        .height(TangbaoTokens.control.minimumTouchTarget)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .borderRadius(TangbaoTokens.radius.pill)
        .accessibilityText('打开会话抽屉')
        .onClick((): void => {
          this.drawerVisible = true;
          this.runPageAction(this.refreshSessions());
        })
      this.modelEffortSelector()
      Button() {
        this.plusIcon(this.palette.primary)
      }
        .width(TangbaoTokens.control.minimumTouchTarget)
        .height(TangbaoTokens.control.minimumTouchTarget)
        .padding(0)
        .enabled(!this.isGenerating())
        .backgroundColor(Color.Transparent)
        .borderRadius(TangbaoTokens.radius.pill)
        .accessibilityText('新建对话')
        .onClick((): void => { this.runPageAction(this.newChat()); })
    }
    .width('100%')
    .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg, top: TangbaoTokens.space.sm })
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private messageRow(message: ChatMessage): void {
    if (message.role === 'user') {
      Row() {
        Blank()
        Column({ space: TangbaoTokens.space.xs }) {
          this.sentAttachmentGrid(message.id)
          if (message.text.trim().length > 0) {
            Text(message.text)
              .constraintSize({ maxWidth: '68%' })
              .padding({ left: TangbaoTokens.space.md, right: TangbaoTokens.space.md, top: 10, bottom: 10 })
              .backgroundColor(this.palette.primary)
              .fontColor('#FFFFFF')
              .fontSize(this.textSize(TangbaoTokens.type.body))
              .lineHeight(24)
              .maxFontScale(2)
              .borderRadius(18)
              .accessibilityText('我的消息，' + message.text)
          }
        }
        .alignItems(HorizontalAlign.End)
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
          imageAttachments: assistantImageAttachments(message),
          progressTimeline: this.progressTimelineFor(message),
          retryableFailure: message.id === this.activeAssistantId && this.latestFailureRetryable,
          failureMessage: message.id === this.activeAssistantId && this.hasTerminalRequestFailure() ? this.errorMessage : '',
          failureAction: message.id === this.activeAssistantId && this.hasTerminalRequestFailure() ? this.latestFailureAction : 'none',
          onCopy: (text: string): void => { this.copy(text); },
          onOpenLink: (url: string): void => { this.openLink(url); },
          onRestart: (messageId: string): void => { this.runPageAction(this.restartAssistant(messageId)); },
          onSettings: (): void => { this.currentRoute = 'settings'; }
        })
        SearchSources({
          sources: sourcesForMessage(this.messageSources, message.id),
          palette: this.palette,
          systemFontScale: this.systemFontScale,
          onOpenSource: (url: string): void => { this.openLink(url); }
        })
        if (message.id === this.activeAssistantId && searchFallbackNotice(this.viewState.request.searchUnavailable).length > 0) {
          Text(searchFallbackNotice(this.viewState.request.searchUnavailable))
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textSecondary)
            .accessibilityText(searchFallbackNotice(this.viewState.request.searchUnavailable))
        }
      }
      .width('100%')
    }
  }

  @Builder
  private inlineComposerError(): void {
    if (this.errorMessage.length > 0 && !this.hasTerminalRequestFailure()) {
      Row({ space: TangbaoTokens.space.sm }) {
        Text(this.errorMessage)
          .layoutWeight(1)
          .fontSize(this.textSize(TangbaoTokens.type.caption))
          .fontColor(this.palette.accent)
          .lineHeight(20)
          .accessibilityText(this.errorMessage)
        Button() {
          this.closeIcon(this.palette.accent)
        }
          .width(40)
          .height(40)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .borderRadius(TangbaoTokens.radius.chip)
          .accessibilityText('关闭错误提示')
          .onClick((): void => { this.errorMessage = ''; })
      }
      .width('100%')
      .padding({ left: TangbaoTokens.space.sm, right: TangbaoTokens.space.xs })
      .backgroundColor(this.palette.primarySoft)
      .borderRadius(TangbaoTokens.radius.chip)
    }
  }

  @Builder
  private composerPanel(): void {
    Column({ space: TangbaoTokens.space.xs }) {
      this.inlineComposerError()
      Column({ space: TangbaoTokens.space.xs }) {
        if (this.draftAttachments.length > 0) {
          Row() {
          if (this.draftAttachments.length > 0) {
            Text(this.draftAttachments.length.toString() + ' / 4')
              .fontSize(this.textSize(TangbaoTokens.type.caption))
              .fontColor(this.palette.textSecondary)
              .maxFontScale(1.5)
              .accessibilityText('已添加 ' + this.draftAttachments.length.toString() + ' 张图片，最多 4 张')
          }
        }
        .width('100%')
        .height(this.draftAttachments.length > 0 ? 24 : 0)
          .alignItems(VerticalAlign.Center)
        }

        if (this.draftAttachments.length > 0) {
          AttachmentStrip({
            items: this.attachmentPreviews(),
            palette: this.palette,
            systemFontScale: this.systemFontScale,
            onRemove: (attachmentId: string): void => { this.runPageAction(this.removeDraftAttachment(attachmentId)); }
          })
        }

        Row() {
          Button() {
            Stack({ alignContent: Alignment.Center }) {
              Row()
                .width(32)
                .height(32)
                .backgroundColor(this.palette.surface)
                .border({ width: 0.5, color: this.palette.outline })
                .borderRadius(TangbaoTokens.radius.pill)
              this.attachmentIcon(this.palette.textSecondary)
            }
            .width(TangbaoTokens.control.minimumTouchTarget)
            .height(TangbaoTokens.control.minimumTouchTarget)
          }
            .width(TangbaoTokens.control.minimumTouchTarget)
            .height(TangbaoTokens.control.minimumTouchTarget)
            .padding(0)
            .enabled(!this.isGenerating())
            .backgroundColor(Color.Transparent)
            .borderRadius(TangbaoTokens.radius.pill)
            .accessibilityText('添加图片')
            .bindMenu([
              { value: '从相册选择', action: (): void => { this.runPageAction(this.addPhotos()); } },
              { value: '拍照', action: (): void => { this.runPageAction(this.addCameraPhoto()); } }
            ])
          TextInput({ text: this.draft, placeholder: '输入你的问题…' })
            .layoutWeight(1)
            .height(TangbaoTokens.control.minimumTouchTarget)
            .maxLength(4000)
            .padding({ left: 0, right: TangbaoTokens.space.xs, top: 0, bottom: 0 })
            .backgroundColor(Color.Transparent)
            .fontSize(this.textSize(TangbaoTokens.type.body))
            .accessibilityText('聊天输入框')
            .onChange((value: string): void => { this.draft = value; })
          Button() {
            Stack({ alignContent: Alignment.Center }) {
              Row()
                .width(32)
                .height(32)
                .backgroundColor(this.palette.primary)
                .borderRadius(TangbaoTokens.radius.pill)
              if (this.isGenerating()) {
                this.stopIcon('#FFFFFF')
              } else {
                this.sendIcon('#FFFFFF')
              }
            }
            .width(TangbaoTokens.control.minimumTouchTarget)
            .height(TangbaoTokens.control.minimumTouchTarget)
          }
            .width(TangbaoTokens.control.minimumTouchTarget)
            .height(TangbaoTokens.control.minimumTouchTarget)
            .padding(0)
            .enabled(this.isGenerating() || this.draft.trim().length > 0 || this.draftAttachments.length > 0)
            .backgroundColor(Color.Transparent)
            .borderRadius(TangbaoTokens.radius.pill)
            .accessibilityText(this.isGenerating() ? '停止生成' : '发送消息')
            .onClick((): void => { this.runPageAction(this.sendOrStop()); })
        }
        .width('100%')
        .height(TangbaoTokens.control.minimumTouchTarget)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.palette.surfaceMuted)
        .border({ width: 0.5, color: this.palette.outline })
        .borderRadius(TangbaoTokens.radius.card)
      }
      .width('100%')
      .constraintSize({ minHeight: 64 })
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: TangbaoTokens.space.sm }) {
        this.headerBar()

        if (this.contextTruncated) {
          Text('本次请求仅携带最近 12 轮文字对话。')
            .width('100%')
            .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg })
            .fontSize(this.textSize(TangbaoTokens.type.caption))
            .fontColor(this.palette.textSecondary)
            .accessibilityText('本次请求仅携带最近 12 轮文字对话')
        }

        if (this.messageCount === 0) {
          this.emptyChatHero()
          Blank()
        } else {
          List({ space: TangbaoTokens.space.md, scroller: this.messageScroller }) {
            LazyForEach(this.messageDataSource, (message: ChatMessage): void => {
              ListItem() {
                this.messageRow(message)
              }
            }, (message: ChatMessage): string => this.messageDataSource.renderKey(message))
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg })
          .cachedCount(12)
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

        Column() {
          this.composerPanel()
        }
        .width('100%')
        .padding({ left: TangbaoTokens.space.lg, right: TangbaoTokens.space.lg, top: TangbaoTokens.space.xs, bottom: TangbaoTokens.space.sm })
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
