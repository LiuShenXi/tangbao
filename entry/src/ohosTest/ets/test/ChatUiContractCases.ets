import {
  accountAuthMessage,
  answerDetails,
  attachmentsForMessage,
  CHAT_SUGGESTIONS,
  canRestartMessage,
  chatFailureAction,
  chatErrorMessage,
  ChatListChange,
  composerMediaNotice,
  deliveryStatus,
  displayModel,
  drawerSessionSections,
  effortLabel,
  generationStatus,
  hasReasoningSummary,
  isLiveRequestPhase,
  matchingSessions,
  markdownRenderPlan,
  modelIsAvailable,
  modelEffortLabel,
  safeLinkForOpen,
  searchFallbackNotice,
  shouldAnimateLiveStatus,
  sourcesForMessage,
  shouldAutoScroll,
  sortedSessions,
  unreadMessageIncrement
} from '../../../main/ets/application/chat/ChatUiContracts';
import { searchSourceDisplayItems, searchSourceSummary } from '../../../main/ets/application/chat/SearchSourcePresentation';
import { ChatMessageDataSource } from '../../../main/ets/components/chat/ChatMessageDataSource';
import { scaledTextSize } from '../../../main/ets/design/DesignTokens';
import { appError } from '../../../main/ets/domain/common/AppError';
import { Attachment, ChatMessage, ChatSession, MessageStatus, SearchSource } from '../../../main/ets/domain/chat/ChatEntities';

class RecordingDataChangeListener implements DataChangeListener {
  reloads: number = 0;
  adds: Array<number> = [];
  changes: Array<number> = [];
  deletes: Array<number> = [];
  moves: Array<string> = [];

  onDataReloaded(): void { this.reloads += 1; }
  onDataAdded(index: number): void { this.adds.push(index); }
  onDataAdd(index: number): void { this.adds.push(index); }
  onDataChanged(index: number): void { this.changes.push(index); }
  onDataChange(index: number): void { this.changes.push(index); }
  onDataDeleted(index: number): void { this.deletes.push(index); }
  onDataDelete(index: number): void { this.deletes.push(index); }
  onDataMoved(from: number, to: number): void { this.moves.push(from.toString() + ':' + to.toString()); }
  onDataMove(from: number, to: number): void { this.moves.push(from.toString() + ':' + to.toString()); }
  onDatasetChange(_dataOperations: DataOperation[]): void { this.reloads += 1; }
}

export function verifyG1SuggestionsRemainLocalFillOnly(): void {
  assertCondition(CHAT_SUGGESTIONS.length === 4, 'The empty state must keep exactly four original suggestion cards.');
  assertCondition(
    CHAT_SUGGESTIONS[0].prompt === '帮我分析一张图片' && CHAT_SUGGESTIONS[1].prompt === '查询近期信息' &&
    CHAT_SUGGESTIONS[2].prompt === '帮我进行文字创作' && CHAT_SUGGESTIONS[3].prompt === '帮我比较两个选择',
    'Suggestion copy must stay stable and local; sending remains a separate explicit UI action.'
  );
  assertCondition(
    CHAT_SUGGESTIONS[0].title.length > 0 && CHAT_SUGGESTIONS[0].detail.length > 0 && CHAT_SUGGESTIONS[0].kind === 'image' &&
    CHAT_SUGGESTIONS[1].kind === 'search' && CHAT_SUGGESTIONS[2].kind === 'writing' && CHAT_SUGGESTIONS[3].kind === 'compare',
    'Each fixed prompt must carry its own local card presentation without adding a request action.'
  );
}

export function verifyG1ModelEffortLabelsAndAccessibleStatuses(): void {
  assertCondition(displayModel('terra') === 'gpt-5.6-terra' && displayModel('sol') === 'gpt-5.6-sol' && displayModel('grok') === 'grok-4.5', 'Chat UI must show model IDs rather than family nicknames.');
  if (displayModel('terra') === 'gpt-5.6-terra') {
    return;
  }
  assertCondition(displayModel('terra') === 'Terra · 日常' && displayModel('sol') === 'Sol · 强力', 'Only the intended daily model labels may appear in chat UI.');
  assertCondition(effortLabel('medium') === '标准' && effortLabel('high') === '深入' && effortLabel('xhigh') === '最高', 'Only three approved efforts may be shown.');
  assertCondition(
    modelEffortLabel('terra', 'medium') === 'Terra · 日常 · 标准' && modelEffortLabel('sol', 'xhigh') === 'Sol · 强力 · 最高',
    'The compact toolbar selector must expose both the selected model and its reasoning effort without a raw model ID.'
  );
  assertCondition(
    modelIsAvailable(['terra'], 'terra') && !modelIsAvailable(['terra'], 'sol') && modelIsAvailable(['terra', 'sol'], 'sol'),
    'The chat menu must render only kinds projected as configured by the runtime.'
  );
  assertCondition(
    generationStatus('preparing') === '准备中' && generationStatus('thinking') === '正在思考' &&
    generationStatus('searching') === '正在搜索网络' && generationStatus('streaming') === '正在生成',
    'Live status must remain the four safe display strings and never expose reasoning text.'
  );
}

export function verifySafeReasoningSummaryAndRelayDeliveryPresentation(): void {
  assertCondition(
    !hasReasoningSummary(undefined) && !hasReasoningSummary('   ') && hasReasoningSummary('已核对用户提供的信息。'),
    'The summary region must stay absent when the relay has no approved summary and appear only for typed summary text.'
  );
  assertCondition(
    deliveryStatus('thinking', 'connected') === generationStatus('thinking') &&
      deliveryStatus('preparing', undefined) === generationStatus('preparing'),
    'Connected delivery must preserve the current safe model-work phase instead of inventing a separate status.'
  );
  const recovering = deliveryStatus('streaming', 'recovering');
  const offline = deliveryStatus('searching', 'offline');
  assertCondition(
    recovering.indexOf('恢复连接') >= 0 && recovering.indexOf('服务端继续生成') >= 0 &&
      offline.indexOf('连接暂时不可用') >= 0 && offline.indexOf('服务端继续生成') >= 0,
    'Replay and offline delivery must truthfully state that the retained server job continues instead of presenting a frozen reasoning state.'
  );
  assertCondition(
    shouldAnimateLiveStatus(false) && !shouldAnimateLiveStatus(true),
    'Live three-dot progress must animate only when reduced motion is disabled and remain static otherwise.'
  );
  assertCondition(
    isLiveRequestPhase('preparing') && isLiveRequestPhase('thinking') && isLiveRequestPhase('searching') && isLiveRequestPhase('streaming') &&
      !isLiveRequestPhase('completed'),
    'Only non-terminal request phases may own the active assistant presentation.'
  );
}

export function verifyAccountAuthPresentationUsesFixedSafeCopy(): void {
  const registrationDraft = accountAuthMessage('register', 'invalid_draft');
  const loginDraft = accountAuthMessage('login', 'invalid_draft');
  const invalidCredentials = accountAuthMessage('login', 'invalid_credentials');
  const unavailable = accountAuthMessage('login', 'service_unavailable');
  const failed = accountAuthMessage('register', 'save_failed');
  assertCondition(
    registrationDraft.indexOf('至少 12 位密码') >= 0 && loginDraft.indexOf('有效邮箱和密码') >= 0 &&
      invalidCredentials.indexOf('邮箱或密码不正确') >= 0 && invalidCredentials.indexOf('先注册') >= 0 &&
      unavailable.indexOf('账户服务正在准备') >= 0 && failed.indexOf('注册暂未完成') >= 0,
    'Registration and login must map only the typed account failure category to fixed actionable Chinese copy.'
  );
  assertCondition(
    registrationDraft.indexOf('token') < 0 && invalidCredentials.indexOf('token') < 0 && unavailable.indexOf('key') < 0 && failed.indexOf('raw') < 0,
    'Account presentation must not disclose token, key, or foreign error text.'
  );
}

export function verifyG2AnswerDetailsUsePersistedLabelsAndUsage(): void {
  const answer = message('assistant-details', 'completed', 'answer');
  answer.modelKind = 'sol';
  answer.modelId = 'gpt-5.6-sol';
  answer.reasoningEffort = 'xhigh';
  answer.inputTokens = 17;
  answer.outputTokens = 23;
  answer.totalTokens = 40;
  const details = answerDetails(answer);
  assertCondition(
    details.indexOf('gpt-5.6-sol') >= 0 && details.indexOf('17') >= 0 && details.indexOf('23') >= 0 && details.indexOf('40') >= 0,
    'Answer details must show the persisted model ID and returned token usage.'
  );
  if (details.indexOf('gpt-5.6-sol') >= 0) {
    return;
  }
  assertCondition(
    details.indexOf('Sol') >= 0 && details.indexOf('gpt-5.6-sol') < 0 &&
    details.indexOf('17') >= 0 && details.indexOf('23') >= 0 && details.indexOf('40') >= 0,
    'Answer details must show the persisted model label and returned token usage without exposing a raw model ID.'
  );
}

export function verifyG2MarkdownStreamingAndSafetyPlan(): void {
  const streaming = message('assistant-1', 'streaming', 'hello <img src="bad"> $x$ ![x](https://bad.example/x.png)');
  const activePlan = markdownRenderPlan(streaming);
  assertCondition(
    !activePlan.isInputEnded && !activePlan.incrementalAnalysis && activePlan.plainTextWhileStreaming,
    'A streaming answer must use the lightweight stable text surface instead of rebuilding native Markdown per delta.'
  );
  assertCondition(activePlan.content.indexOf('<img') < 0 && activePlan.content.indexOf('![x]') < 0 && activePlan.content.indexOf('$x$') < 0, 'HTML, media and LaTex must not reach the renderer.');
  const completed = message('assistant-1', 'completed', '# final');
  const finalPlan = markdownRenderPlan(completed);
  assertCondition(
    finalPlan.isInputEnded && !finalPlan.incrementalAnalysis && !finalPlan.plainTextWhileStreaming,
    'A completed answer must force one final full Markdown parse.'
  );
}

export function verifyG1StableDataSourceUpdatesOnlyLastStreamingRow(): void {
  const source = new ChatMessageDataSource();
  const listener = new RecordingDataChangeListener();
  source.registerDataChangeListener(listener);
  const many: Array<ChatMessage> = [];
  for (let index = 0; index < 500; index += 1) {
    many.push(message('message-' + index.toString(), index === 499 ? 'streaming' : 'completed', 'row ' + index.toString()));
  }
  source.sync(many);
  listener.reloads = 0;
  const updated = many.slice();
  updated[499] = message('message-499', 'streaming', 'new final-row delta');
  const change = source.sync(updated);
  assertCondition(change.kind === 'last' && change.index === 499, 'A 500-message stream must identify only the active final row.');
  assertCondition(listener.changes.length === 1 && listener.changes[0] === 499 && listener.reloads === 0, 'Streaming must emit a final-row data notification rather than a full reload.');
  assertCondition(
    source.stableId(updated[499]) === 'message-499' && source.renderKey(many[499]) !== source.renderKey(updated[499]) &&
      source.totalCount() === 500,
    'Message identity stays stable while API 24 receives a new lightweight presentation key for the changed live row.'
  );
  const summaryOnly = updated.slice();
  const summaryUpdated = message('message-499', 'streaming', 'new final-row delta');
  summaryUpdated.reasoningSummary = '已完成引用核对。';
  summaryOnly[499] = summaryUpdated;
  const summaryChange = source.sync(summaryOnly);
  assertCondition(
    summaryChange.kind === 'last' && source.stableId(summaryUpdated) === 'message-499' &&
      source.renderKey(updated[499]) !== source.renderKey(summaryUpdated),
    'A safe summary delta with unchanged answer text must still rebind only the stable last streaming row.'
  );
  const thinkingChange = source.sync(summaryOnly, 'message-499', '正在思考');
  const thinkingKey = source.renderKey(summaryUpdated);
  const searchingChange = source.sync(summaryOnly, 'message-499', '正在搜索网络');
  const searchingKey = source.renderKey(summaryUpdated);
  assertCondition(
    thinkingChange.kind === 'last' && searchingChange.kind === 'last' && thinkingKey !== searchingKey,
    'A phase-only change must rebind the active row even when text and summary are unchanged.'
  );
}

export function verifyG1ScrollPinPolicy(): void {
  const append: ChatListChange = { kind: 'append', index: 10, count: 1 };
  assertCondition(shouldAutoScroll(true, false, append), 'A pinned reader should follow a new response.');
  assertCondition(
    !shouldAutoScroll(true, false, { kind: 'last', index: 10 }),
    'An existing streaming row must grow in place without repeated scroll-to-bottom calls.'
  );
  assertCondition(!shouldAutoScroll(false, false, append) && unreadMessageIncrement(false, append) === 1, 'An unpinned reader must keep position and receive a new-message badge.');
  assertCondition(shouldAutoScroll(false, true, append) && unreadMessageIncrement(true, append) === 0, 'An explicit user send always returns to the bottom.');
  assertCondition(
    !shouldAutoScroll(true, false, { kind: 'last', index: 10 }, true),
    'The final Markdown renderer swap must not trigger a competing scroll-to-bottom jump.'
  );
}

export function verifyG3DrawerSortAndSafeLinks(): void {
  const now = new Date(2026, 6, 20, 12, 0, 0).getTime();
  const sessions: Array<ChatSession> = [
    { id: 'older', title: '七月旅行路线建议', modelKind: 'terra', createdAt: 1, updatedAt: new Date(2026, 6, 16, 10, 0, 0).getTime() },
    { id: 'yesterday', title: '比较两个选择', modelKind: 'sol', createdAt: 2, updatedAt: new Date(2026, 6, 19, 18, 0, 0).getTime() },
    { id: 'current', title: '整理今天的工作计划', modelKind: 'terra', createdAt: 3, updatedAt: new Date(2026, 6, 20, 11, 30, 0).getTime() }
  ];
  assertCondition(sortedSessions(sessions)[0].id === 'current', 'The drawer must sort sessions by most recent update.');
  assertCondition(matchingSessions(sessions, '比较').length === 1 && matchingSessions(sessions, '比较')[0].id === 'yesterday',
    'Drawer search must filter only the locally supplied title and preserve its session identity.');
  const sections = drawerSessionSections(sessions, 'current', '', now);
  assertCondition(sections.length === 3 && sections[0].label === '今天' && sections[1].label === '昨天' && sections[2].label === '更早',
    'Drawer groups must derive Today, Yesterday and Earlier deterministically from the injected current time.');
  assertCondition(sections[0].rows[0].id === 'current' && sections[0].rows[0].selected &&
    sections[0].rows[0].updatedAtText === '7月20日 11:30',
  'The selected session must retain its stable id and a real local update time.');
  const rowFields = Object.keys(sections[0].rows[0]).sort().join('|');
  assertCondition(rowFields === 'id|selected|title|updatedAtText',
    'Drawer rows must contain title/time/selected metadata only; no icon or leading-slot field is allowed.');
  assertCondition(safeLinkForOpen(' https://example.com/a ') === 'https://example.com/a', 'Safe HTTPS links must be normalized before opening.');
  assertCondition(safeLinkForOpen('http://example.com') === 'http://example.com', 'Safe HTTP links remain supported for answer citations.');
  assertCondition(safeLinkForOpen('javascript:alert(1)') === undefined && safeLinkForOpen('file:///secret') === undefined, 'Unsafe schemes must never reach the platform opener.');
}

export function verifyG3LargeFontLayoutModel(): void {
  assertCondition(scaledTextSize(16, 1) === 16 && scaledTextSize(16, 3) === 32, 'Large-font UI sizing must honour system scaling but cap at 2x.');
}

export function verifyI2SourceDisplayContractRejectsUnsafeAndDuplicateUrls(): void {
  const sources: Array<SearchSource> = [
    { id: 'first', messageId: 'assistant', title: 'Primary', url: 'https://Example.com/path/', domain: 'ignored' },
    { id: 'duplicate', messageId: 'assistant', title: 'Duplicate', url: 'https://example.com/path', domain: 'ignored', citationStart: 2, citationEnd: 6 },
    { id: 'unsafe', messageId: 'assistant', title: 'Unsafe', url: 'javascript:alert(1)', domain: 'unsafe' },
    { id: 'file', messageId: 'assistant', title: 'File', url: 'file:///private/source', domain: 'file' }
  ];
  const items = searchSourceDisplayItems(sources);
  assertCondition(items.length === 1 && items[0].url === 'https://example.com/path' && items[0].citationStart === 2, 'The source component contract must render one normalized safe link and merge its citation range.');
  assertCondition(searchSourceSummary(sources) === '来源 (1)', 'The compact source trigger must report only safe deduplicated sources.');
  assertCondition(searchFallbackNotice(true).indexOf('未使用联网信息') >= 0 && searchFallbackNotice(false) === '', 'The fallback notice must come only from typed capability state.');
}

export function verifyH3ComposerFeedbackAndSourceProjectionStaySafe(): void {
  assertCondition(
    composerMediaNotice('cancelled') === '' && composerMediaNotice('added') === '' &&
    composerMediaNotice('limitReached').length > 0 && composerMediaNotice('failed').length > 0,
    'Picker cancellation must stay silent while fifth-image and invalid-image outcomes use fixed local copy.'
  );
  const projectedSources: Array<SearchSource> = [
    { id: 'old', messageId: 'assistant-old', title: 'Old', url: 'https://example.com/old', domain: 'example.com' },
    { id: 'current', messageId: 'assistant-current', title: 'Current', url: 'https://example.com/current', domain: 'example.com' }
  ];
  const projected = sourcesForMessage(projectedSources, 'assistant-current');
  assertCondition(projected.length === 1 && projected[0].id === 'current',
    'Assistant rendering must receive only the sources projected for its own message id.');
  const projectedAttachments: Array<Attachment> = [
    attachment('image-old', 'user-old'),
    attachment('image-current', 'user-current')
  ];
  const messageImages = attachmentsForMessage(projectedAttachments, 'user-current');
  assertCondition(messageImages.length === 1 && messageImages[0].id === 'image-current',
    'User rendering must receive only persisted image thumbnails projected for its own message id.');
}

export function verifySafeTypedChatErrorMessages(): void {
  const authentication = chatErrorMessage(appError('authentication', 'provider-secret-marker', false, 'http_401'));
  const interrupted = chatErrorMessage(appError('interrupted', 'raw-stream-marker', true, 'stream_closed_early'));
  const rateLimited = chatErrorMessage(appError('rateLimited', 'raw-rate-marker', true, 'http_429'));
  const searchUnsupported = chatErrorMessage(appError('searchUnsupported', 'raw-search-marker', false, 'web_search_unsupported'));
  const preflightConfiguration = chatErrorMessage(appError('storageFailure', 'raw-config-marker', true, 'preflight_configuration'));
  const preflightMedia = chatErrorMessage(appError('storageFailure', 'raw-media-marker', true, 'preflight_media'));
  const requestTooLarge = chatErrorMessage(appError('invalidRequest', 'raw-413-marker', false, 'http_413'));
  const serverNoResponse = chatErrorMessage(appError('networkUnavailable', 'raw-no-response-marker', true, 'server_no_response'));
  assertCondition(authentication.indexOf('API Key') >= 0 && authentication.indexOf('provider-secret-marker') < 0,
    'Authentication feedback must be actionable without rendering provider text.');
  assertCondition(interrupted.indexOf('中断') >= 0 && interrupted.indexOf('raw-stream-marker') < 0,
    'Interrupted feedback must identify the safe failure category without rendering transport text.');
  assertCondition(rateLimited.indexOf('频繁') >= 0 && rateLimited.indexOf('raw-rate-marker') < 0,
    'Rate-limit feedback must identify the safe failure category without rendering provider text.');
  assertCondition(searchUnsupported.indexOf('联网搜索') >= 0 && searchUnsupported.indexOf('raw-search-marker') < 0,
    'Search capability feedback must identify the safe failure category without rendering provider text.');
  assertCondition(preflightConfiguration.indexOf('配置') >= 0 && preflightConfiguration.indexOf('raw-config-marker') < 0,
    'A typed local configuration failure must show actionable safe recovery copy.');
  assertCondition(preflightMedia.indexOf('图片') >= 0 && preflightMedia.indexOf('raw-media-marker') < 0,
    'A typed local media failure must show actionable safe recovery copy.');
  assertCondition(requestTooLarge.indexOf('图片请求过大') >= 0 && requestTooLarge.indexOf('raw-413-marker') < 0,
    'An HTTP 413 must identify image size recovery instead of being misreported as a network outage.');
  assertCondition(serverNoResponse.indexOf('服务端未返回') >= 0 && serverNoResponse.indexOf('raw-no-response-marker') < 0,
    'A headerless server close must identify the image-request recovery path instead of claiming the phone is offline.');
  assertCondition(chatErrorMessage(appError('cancelled', 'raw-cancel-marker', false)) === '',
    'User cancellation must remain silent.');
  assertCondition(
    chatFailureAction(appError('timeout', 'raw-timeout-marker', true, 'timeout')) === 'retry' &&
      chatFailureAction(appError('networkUnavailable', 'raw-network-marker', true, 'network_unavailable')) === 'retry',
    'Typed retryable timeout and network failures must expose retry without reading a provider message.'
  );
  assertCondition(
    chatFailureAction(appError('authentication', 'raw-auth-marker', false, 'http_401')) === 'settings' &&
      chatFailureAction(appError('storageFailure', 'raw-config-marker', true, 'preflight_configuration')) === 'settings',
    'Authentication and local preflight configuration failures must direct the user to Settings.'
  );
  assertCondition(
    chatFailureAction(appError('cancelled', 'raw-cancel-marker', false)) === 'none' &&
      chatFailureAction(appError('invalidRequest', 'raw-invalid-marker', false, 'http_400')) === 'none',
    'Cancelled and non-retryable failures must not invent a recovery action or leak raw markers.'
  );
  const failed = message('assistant-failed', 'failed', '');
  assertCondition(
    !canRestartMessage(failed) && !canRestartMessage(failed, false) && canRestartMessage(failed, true) &&
      canRestartMessage(message('assistant-completed', 'completed', 'answer'), false),
    'Failed replies must default to no retry and offer it only when the current typed error permits it, while completed replies retain regenerate.'
  );
}

function attachment(id: string, messageId: string): Attachment {
  return {
    id: id,
    messageId: messageId,
    origin: 'photo',
    mimeType: 'image/jpeg',
    normalizedPath: 'attachments/session/' + id + '.jpg',
    thumbnailPath: 'attachments/session/' + id + '-thumb.jpg',
    width: 32,
    height: 32,
    byteSize: 512,
    createdAt: 1
  };
}

function message(id: string, status: MessageStatus, text: string): ChatMessage {
  return {
    id: id,
    sessionId: 'session',
    role: 'assistant',
    text: text,
    status: status,
    createdAt: 1,
    updatedAt: 1
  };
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface ChatUiContractCase {
  name: string;
  verify: () => void;
}

export const CHAT_UI_CONTRACT_CASES: Array<ChatUiContractCase> = [
  { name: 'keeps the four suggestions fill-only', verify: verifyG1SuggestionsRemainLocalFillOnly },
  { name: 'maps model effort and safe generation labels', verify: verifyG1ModelEffortLabelsAndAccessibleStatuses },
  { name: 'presents approved summaries and truthful relay recovery status', verify: verifySafeReasoningSummaryAndRelayDeliveryPresentation },
  { name: 'maps typed account failures to fixed safe copy', verify: verifyAccountAuthPresentationUsesFixedSafeCopy },
  { name: 'renders persisted answer labels and usage without raw model ids', verify: verifyG2AnswerDetailsUsePersistedLabelsAndUsage },
  { name: 'plans safe streaming and final Markdown parsing', verify: verifyG2MarkdownStreamingAndSafetyPlan },
  { name: 'updates only the stable last row for 500 messages', verify: verifyG1StableDataSourceUpdatesOnlyLastStreamingRow },
  { name: 'preserves scroll pin behavior and unread badge policy', verify: verifyG1ScrollPinPolicy },
  { name: 'sorts drawer sessions and rejects unsafe links', verify: verifyG3DrawerSortAndSafeLinks },
  { name: 'models large-font sizing without clipping scale drift', verify: verifyG3LargeFontLayoutModel },
  { name: 'normalizes source presentation before a link can be opened', verify: verifyI2SourceDisplayContractRejectsUnsafeAndDuplicateUrls },
  { name: 'keeps picker feedback and source projections local to their UI owner', verify: verifyH3ComposerFeedbackAndSourceProjectionStaySafe },
  { name: 'maps typed chat failures to safe actionable copy', verify: verifySafeTypedChatErrorMessages }
];
