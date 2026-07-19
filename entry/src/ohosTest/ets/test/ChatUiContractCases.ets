import {
  answerDetails,
  CHAT_SUGGESTIONS,
  ChatListChange,
  composerMediaNotice,
  displayModel,
  effortLabel,
  generationStatus,
  markdownRenderPlan,
  safeLinkForOpen,
  searchFallbackNotice,
  sourcesForMessage,
  shouldAutoScroll,
  sortedSessions,
  unreadMessageIncrement
} from '../../../main/ets/application/chat/ChatUiContracts';
import { searchSourceDisplayItems, searchSourceSummary } from '../../../main/ets/application/chat/SearchSourcePresentation';
import { ChatMessageDataSource } from '../../../main/ets/components/chat/ChatMessageDataSource';
import { scaledTextSize } from '../../../main/ets/design/DesignTokens';
import { ChatMessage, ChatSession, MessageStatus, SearchSource } from '../../../main/ets/domain/chat/ChatEntities';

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
    CHAT_SUGGESTIONS[0] === '帮我分析一张图片' && CHAT_SUGGESTIONS[1] === '查询近期信息' &&
    CHAT_SUGGESTIONS[2] === '帮我进行文字创作' && CHAT_SUGGESTIONS[3] === '帮我比较两个选择',
    'Suggestion copy must stay stable and local; sending remains a separate explicit UI action.'
  );
}

export function verifyG1ModelEffortLabelsAndAccessibleStatuses(): void {
  assertCondition(displayModel('terra') === 'Terra · 日常' && displayModel('sol') === 'Sol · 强力', 'Only the intended daily model labels may appear in chat UI.');
  assertCondition(effortLabel('medium') === '标准' && effortLabel('high') === '深入' && effortLabel('xhigh') === '最高', 'Only three approved efforts may be shown.');
  assertCondition(
    generationStatus('preparing') === '准备中' && generationStatus('thinking') === '正在思考' &&
    generationStatus('searching') === '正在搜索网络' && generationStatus('streaming') === '正在生成',
    'Live status must remain the four safe display strings and never expose reasoning text.'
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
    details.indexOf('Sol') >= 0 && details.indexOf('gpt-5.6-sol') < 0 &&
    details.indexOf('17') >= 0 && details.indexOf('23') >= 0 && details.indexOf('40') >= 0,
    'Answer details must show the persisted model label and returned token usage without exposing a raw model ID.'
  );
}

export function verifyG2MarkdownStreamingAndSafetyPlan(): void {
  const streaming = message('assistant-1', 'streaming', 'hello <img src="bad"> $x$ ![x](https://bad.example/x.png)');
  const activePlan = markdownRenderPlan(streaming);
  assertCondition(!activePlan.isInputEnded && activePlan.incrementalAnalysis, 'A streaming answer must opt into incremental parsing.');
  assertCondition(activePlan.content.indexOf('<img') < 0 && activePlan.content.indexOf('![x]') < 0 && activePlan.content.indexOf('$x$') < 0, 'HTML, media and LaTex must not reach the renderer.');
  const completed = message('assistant-1', 'completed', '# final');
  const finalPlan = markdownRenderPlan(completed);
  assertCondition(finalPlan.isInputEnded && !finalPlan.incrementalAnalysis, 'A completed answer must force one final full parse.');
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
  assertCondition(source.stableId(updated[499]) === 'message-499' && source.totalCount() === 500, 'Stable message IDs and 500-row count must survive the delta update.');
}

export function verifyG1ScrollPinPolicy(): void {
  const append: ChatListChange = { kind: 'append', index: 10, count: 1 };
  assertCondition(shouldAutoScroll(true, false, append), 'A pinned reader should follow a new response.');
  assertCondition(!shouldAutoScroll(false, false, append) && unreadMessageIncrement(false, append) === 1, 'An unpinned reader must keep position and receive a new-message badge.');
  assertCondition(shouldAutoScroll(false, true, append) && unreadMessageIncrement(true, append) === 0, 'An explicit user send always returns to the bottom.');
}

export function verifyG3DrawerSortAndSafeLinks(): void {
  const sessions: Array<ChatSession> = [
    { id: 'old', title: '旧会话', modelKind: 'terra', createdAt: 1, updatedAt: 10 },
    { id: 'new', title: '新会话', modelKind: 'sol', createdAt: 2, updatedAt: 20 }
  ];
  assertCondition(sortedSessions(sessions)[0].id === 'new', 'The drawer must sort sessions by most recent update.');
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
  { name: 'renders persisted answer labels and usage without raw model ids', verify: verifyG2AnswerDetailsUsePersistedLabelsAndUsage },
  { name: 'plans safe streaming and final Markdown parsing', verify: verifyG2MarkdownStreamingAndSafetyPlan },
  { name: 'updates only the stable last row for 500 messages', verify: verifyG1StableDataSourceUpdatesOnlyLastStreamingRow },
  { name: 'preserves scroll pin behavior and unread badge policy', verify: verifyG1ScrollPinPolicy },
  { name: 'sorts drawer sessions and rejects unsafe links', verify: verifyG3DrawerSortAndSafeLinks },
  { name: 'models large-font sizing without clipping scale drift', verify: verifyG3LargeFontLayoutModel },
  { name: 'normalizes source presentation before a link can be opened', verify: verifyI2SourceDisplayContractRejectsUnsafeAndDuplicateUrls },
  { name: 'keeps picker feedback and source projections local to their UI owner', verify: verifyH3ComposerFeedbackAndSourceProjectionStaySafe }
];
