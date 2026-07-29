import { Attachment, ChatMessage, ChatSession, SearchSource } from '../../domain/chat/ChatEntities';
import { AppError } from '../../domain/common/AppError';
import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';
import { RequestPhase } from '../../domain/request/RequestState';
import { normalizeOpenableUrl } from '../../domain/url/UrlPolicy';

export type ChatSuggestionKind = 'image' | 'search' | 'writing' | 'compare';

/** Fixed local card content. Selecting one must never invoke the network. */
export interface ChatSuggestion {
  readonly prompt: string;
  readonly title: string;
  readonly detail: string;
  readonly kind: ChatSuggestionKind;
}

export const CHAT_SUGGESTIONS: Array<ChatSuggestion> = [
  { prompt: '帮我分析一张图片', title: '分析一张图片', detail: '识别内容，提取重点', kind: 'image' },
  { prompt: '查询近期信息', title: '查询近期信息', detail: '搜索动态，快速核实', kind: 'search' },
  { prompt: '帮我进行文字创作', title: '帮我写点东西', detail: '从初稿到修改润色', kind: 'writing' },
  { prompt: '帮我比较两个选择', title: '比较两个选择', detail: '梳理差异，辅助判断', kind: 'compare' }
];

export type DrawerSessionGroup = 'today' | 'yesterday' | 'earlier';

/**
 * The drawer deliberately has no icon/leading-slot field. A title, its real
 * update time and selected state are the complete safe local-session display.
 */
export interface DrawerSessionRow {
  readonly id: string;
  readonly title: string;
  readonly updatedAtText: string;
  readonly selected: boolean;
}

export interface DrawerSessionSection {
  readonly group: DrawerSessionGroup;
  readonly label: string;
  readonly rows: Array<DrawerSessionRow>;
}

export type ChatListChangeKind = 'none' | 'last' | 'append' | 'reload';

export interface ChatListChange {
  kind: ChatListChangeKind;
  index?: number;
  count?: number;
}

export interface MarkdownRenderPlan {
  content: string;
  isInputEnded: boolean;
  incrementalAnalysis: boolean;
  plainTextWhileStreaming: boolean;
}

/**
 * The streaming renderer deliberately receives only presentation-safe Markdown.
 * Media, raw HTML, and LaTex remain plain, non-executable text in the answer.
 */
export function safeMarkdownContent(value: string): string {
  return value
    .replace(/!\[[^\]]*\]\([^\n)]*\)/g, '[图片内容未在此显示]')
    .replace(/<[^>\n]*>/g, '')
    .replace(/\$\$[^$]*\$\$/g, '[公式内容未在此显示]')
    .replace(/\$[^$\n]+\$/g, '[公式内容未在此显示]');
}

/**
 * Active replies stay on a lightweight plain-text surface. Rebuilding the
 * native Markdown component for every delta causes the whole list row to
 * remeasure and visibly jump on device. Terminal replies receive one full
 * Markdown parse after the stream settles.
 */
export function markdownRenderPlan(message: ChatMessage): MarkdownRenderPlan {
  const streaming = message.status === 'streaming';
  return {
    content: safeMarkdownContent(message.text),
    isInputEnded: !streaming,
    incrementalAnalysis: false,
    plainTextWhileStreaming: streaming
  };
}

export function listChangeFor(previous: Array<ChatMessage>, next: Array<ChatMessage>): ChatListChange {
  if (previous.length === 0 && next.length === 0) {
    return { kind: 'none' };
  }
  if (next.length === previous.length + 1 && stablePrefixMatches(previous, next)) {
    return { kind: 'append', index: next.length - 1, count: 1 };
  }
  if (next.length === previous.length && next.length > 0 && stablePrefixMatches(previous.slice(0, previous.length - 1), next)) {
    const lastIndex = next.length - 1;
    if (previous[lastIndex] !== next[lastIndex]) {
      return { kind: 'last', index: lastIndex };
    }
    return { kind: 'none' };
  }
  if (sameIds(previous, next)) {
    return { kind: 'none' };
  }
  return { kind: 'reload' };
}

/**
 * The viewport stays still while the reader is above the newest answer. The
 * streaming-to-terminal renderer swap is deliberately excluded: scrolling
 * to the bottom during that one-time Markdown remeasure makes the whole
 * transcript jump, even when its live text stayed anchored correctly.
 */
export function shouldAutoScroll(
  isPinnedToBottom: boolean,
  userJustSent: boolean,
  change: ChatListChange,
  terminalRendererSwap: boolean = false
): boolean {
  if (terminalRendererSwap) {
    return false;
  }
  // Existing rows grow in place. Repeated scroll-to-bottom calls for `last`
  // updates fight ArkUI's list measurement and move the whole transcript.
  return userJustSent || (isPinnedToBottom && change.kind === 'append');
}

export function unreadMessageIncrement(isPinnedToBottom: boolean, change: ChatListChange): number {
  if (isPinnedToBottom || (change.kind !== 'append' && change.kind !== 'last')) {
    return 0;
  }
  return 1;
}

export function generationStatus(phase: RequestPhase): string {
  if (phase === 'preparing') {
    return '准备中';
  }
  if (phase === 'thinking') {
    return '正在思考';
  }
  if (phase === 'searching') {
    return '正在搜索网络';
  }
  if (phase === 'streaming') {
    return '正在生成';
  }
  return '';
}

/** Only these phases own the live assistant presentation and its stop control. */
export function isLiveRequestPhase(phase: RequestPhase): boolean {
  return phase === 'preparing' || phase === 'thinking' || phase === 'searching' || phase === 'streaming';
}

/**
 * Relay delivery health is a separate, typed presentation concern from the
 * model work phase. Pages never infer it from socket/provider details.
 */
export function deliveryStatus(
  phase: RequestPhase,
  deliveryState?: 'connected' | 'recovering' | 'offline'
): string {
  if (deliveryState === 'recovering') {
    return '正在恢复连接，回答已在服务端继续生成';
  }
  if (deliveryState === 'offline') {
    return '连接暂时不可用，回答仍在服务端继续生成';
  }
  return generationStatus(phase);
}

/** The component receives only a relay-approved safe summary projection. */
export function hasReasoningSummary(summary: string | undefined): boolean {
  return summary !== undefined && summary.trim().length > 0;
}

/** Reduced-motion mode keeps the same status information but removes pulsing. */
export function shouldAnimateLiveStatus(reducedMotion: boolean): boolean {
  return !reducedMotion;
}

export type AccountAuthMode = 'register' | 'login';
export type AccountAuthFailureCode = 'invalid_draft' | 'invalid_credentials' | 'service_unavailable' | 'save_failed';

/** Account failures are reduced to fixed local copy before reaching ArkUI. */
export function accountAuthMessage(mode: AccountAuthMode, code: AccountAuthFailureCode): string {
  if (code === 'invalid_draft') {
    return mode === 'register' ? '请输入有效邮箱和至少 12 位密码。' : '请输入有效邮箱和密码。';
  }
  if (code === 'invalid_credentials') {
    return '邮箱或密码不正确；还没有账户请先注册。';
  }
  if (code === 'service_unavailable') {
    return '账户服务正在准备，请稍后重试。';
  }
  return mode === 'register' ? '注册暂未完成，请稍后重试。' : '登录暂未完成，请稍后重试。';
}

/** Render only from the typed capability state, never from a provider error body. */
export function searchFallbackNotice(searchUnavailable: boolean | undefined): string {
  return searchUnavailable === true ? '联网搜索暂不可用，本次回答未使用联网信息。' : '';
}

/** Keeps picker cancellation silent while surfacing only fixed local outcomes. */
export function composerMediaNotice(kind: 'added' | 'cancelled' | 'failed' | 'limitReached'): string {
  if (kind === 'limitReached') {
    return '每条消息最多添加 4 张图片。';
  }
  if (kind === 'failed') {
    return '图片无法使用，请选择另一张图片。';
  }
  return '';
}

/** Message-id projection keeps persisted citations independent from answer text. */
export function sourcesForMessage(sources: Array<SearchSource>, messageId: string): Array<SearchSource> {
  const result: Array<SearchSource> = [];
  for (let index = 0; index < sources.length; index += 1) {
    if (sources[index].messageId === messageId) {
      result.push(sources[index]);
    }
  }
  return result;
}

/** Message-id projection keeps persisted image thumbnails attached to their user turn. */
export function attachmentsForMessage(attachments: Array<Attachment>, messageId: string): Array<Attachment> {
  const result: Array<Attachment> = [];
  for (let index = 0; index < attachments.length; index += 1) {
    if (attachments[index].messageId === messageId) {
      result.push(attachments[index]);
    }
  }
  return result;
}

export function effortLabel(effort: ReasoningEffort): string {
  if (effort === 'high') {
    return '深入';
  }
  if (effort === 'xhigh') {
    return '最高';
  }
  return '标准';
}

export function displayModel(kind: ModelKind | undefined): string {
  if (kind === 'sol') return 'gpt-5.6-sol';
  if (kind === 'terra') return 'gpt-5.6-terra';
  if (kind === 'grok') return 'grok-4.5';
  return kind === 'sol' ? 'Sol · 强力' : 'Terra · 日常';
}

/** The popup receives only this safe configured-model projection from the runtime. */
export function modelIsAvailable(availableKinds: Array<ModelKind>, kind: ModelKind): boolean {
  return availableKinds.indexOf(kind) >= 0;
}

/** A single toolbar label keeps the next-request model and effort visible together. */
export function modelEffortLabel(kind: ModelKind | undefined, effort: ReasoningEffort): string {
  return displayModel(kind) + ' · ' + effortLabel(effort);
}

/**
 * Per-answer details use the persisted response snapshot. The daily chat
 * surface keeps a human-readable model label; editable provider IDs stay in
 * Settings.
 */
export function answerDetails(message: ChatMessage): string {
  const model = message.modelKind === undefined ? '未记录' : displayModel(message.modelKind);
  const effort = message.reasoningEffort === undefined ? '未记录' : effortLabel(message.reasoningEffort);
  const input = message.inputTokens === undefined ? '—' : message.inputTokens.toString();
  const output = message.outputTokens === undefined ? '—' : message.outputTokens.toString();
  const total = message.totalTokens === undefined ? '—' : message.totalTokens.toString();
  return '模型：' + model + '\n思考：' + effort +
    '\nToken：输入 ' + input + ' · 输出 ' + output + ' · 共 ' + total;
}

export function sortedSessions(sessions: Array<ChatSession>): Array<ChatSession> {
  return sessions.slice().sort((left: ChatSession, right: ChatSession): number => right.updatedAt - left.updatedAt);
}

/** Filters only the local session title and retains the shared recent-first policy. */
export function matchingSessions(sessions: Array<ChatSession>, titleQuery: string): Array<ChatSession> {
  const query = titleQuery.trim().toLowerCase();
  if (query.length === 0) {
    return sortedSessions(sessions);
  }
  const matches: Array<ChatSession> = [];
  for (let index = 0; index < sessions.length; index += 1) {
    const session = sessions[index];
    if (session.title.toLowerCase().indexOf(query) >= 0) {
      matches.push(session);
    }
  }
  return sortedSessions(matches);
}

/**
 * Builds deterministic local drawer sections without introducing message
 * previews, account data, leading icons, or a second session ordering policy.
 */
export function drawerSessionSections(
  sessions: Array<ChatSession>,
  currentSessionId: string,
  titleQuery: string,
  now: number
): Array<DrawerSessionSection> {
  const today: Array<DrawerSessionRow> = [];
  const yesterday: Array<DrawerSessionRow> = [];
  const earlier: Array<DrawerSessionRow> = [];
  const matched = matchingSessions(sessions, titleQuery);
  for (let index = 0; index < matched.length; index += 1) {
    const session = matched[index];
    const row: DrawerSessionRow = {
      id: session.id,
      title: session.title,
      updatedAtText: sessionUpdatedAtText(session.updatedAt),
      selected: session.id === currentSessionId
    };
    const group = sessionDayGroup(session.updatedAt, now);
    if (group === 'today') {
      today.push(row);
    } else if (group === 'yesterday') {
      yesterday.push(row);
    } else {
      earlier.push(row);
    }
  }
  const sections: Array<DrawerSessionSection> = [];
  if (today.length > 0) {
    sections.push({ group: 'today', label: '今天', rows: today });
  }
  if (yesterday.length > 0) {
    sections.push({ group: 'yesterday', label: '昨天', rows: yesterday });
  }
  if (earlier.length > 0) {
    sections.push({ group: 'earlier', label: '更早', rows: earlier });
  }
  return sections;
}

function sessionDayGroup(updatedAt: number, now: number): DrawerSessionGroup {
  const daysApart = calendarDayNumber(now) - calendarDayNumber(updatedAt);
  if (daysApart <= 0) {
    return 'today';
  }
  if (daysApart === 1) {
    return 'yesterday';
  }
  return 'earlier';
}

function calendarDayNumber(value: number): number {
  const date = new Date(value);
  return Date.UTC(date.getFullYear(), date.getMonth(), date.getDate()) / 86400000;
}

function sessionUpdatedAtText(value: number): string {
  const date = new Date(value);
  return (date.getMonth() + 1).toString() + '月' + date.getDate().toString() + '日 ' +
    paddedNumber(date.getHours()) + ':' + paddedNumber(date.getMinutes());
}

function paddedNumber(value: number): string {
  return value < 10 ? '0' + value.toString() : value.toString();
}

export function canRestartMessage(message: ChatMessage, retryableFailure: boolean = false): boolean {
  if (message.role !== 'assistant') {
    return false;
  }
  if (message.status === 'failed') {
    return retryableFailure;
  }
  return message.status === 'completed' || message.status === 'cancelled' || message.status === 'interrupted';
}

/**
 * Keeps terminal-reply recovery presentation tied to the typed error rather
 * than error wording. In particular, no provider text is ever inspected by
 * the chat surface to decide whether it can offer a recovery action.
 */
export type ChatFailureAction = 'retry' | 'settings' | 'none';

export function chatFailureAction(error: AppError | undefined): ChatFailureAction {
  if (error === undefined || error.kind === 'cancelled') {
    return 'none';
  }
  if (error.kind === 'authentication' ||
    (error.kind === 'storageFailure' && error.code === 'preflight_configuration')) {
    return 'settings';
  }
  return error.retryable ? 'retry' : 'none';
}

export function safeLinkForOpen(value: string): string | undefined {
  const normalized = normalizeOpenableUrl(value);
  return normalized.valid ? normalized.value : undefined;
}

/** Map only the typed safe category to local UI copy; never render provider text. */
export function chatErrorMessage(error: AppError | undefined): string {
  if (error === undefined) {
    return '暂时无法完成请求，请重试。';
  }
  if (error.kind === 'authentication') {
    return 'API Key 无效或无权限，请到设置中检查。';
  }
  if (error.kind === 'rateLimited') {
    return '请求过于频繁，请稍后重试。';
  }
  if (error.kind === 'timeout') {
    return '请求超时，请重试。';
  }
  if (error.kind === 'networkUnavailable') {
    if (error.code === 'server_no_response') {
      return '服务端未返回图片请求结果，请重试或减少图片数量。';
    }
    return '网络连接异常，请检查网络后重试。';
  }
  if (error.kind === 'invalidRequest') {
    if (error.code === 'http_413' || error.code === 'request_body_too_large') {
      return '图片请求过大，请减少图片数量或重新选择后重试。';
    }
    if (error.code === 'image_unavailable' || error.code === 'image_encode') {
      return '图片暂时无法读取，请重新选择后重试。';
    }
    return '请求内容或模型配置不兼容，请修改问题、移除图片或检查模型设置。';
  }
  if (error.kind === 'searchUnsupported') {
    return '当前服务暂不支持联网搜索，请重试或检查模型设置。';
  }
  if (error.kind === 'interrupted') {
    return '回答连接意外中断，请重试。';
  }
  if (error.kind === 'storageFailure') {
    if (error.code === 'preflight_configuration') {
      return '本地配置暂不可用，请到设置检查后重试。';
    }
    if (error.code === 'preflight_media') {
      return '图片暂时无法保存，请重新选择后重试。';
    }
    return '本地数据保存失败，请重试。';
  }
  if (error.kind === 'cancelled') {
    return '';
  }
  return '暂时无法完成请求，请重试。';
}

function stablePrefixMatches(previous: Array<ChatMessage>, next: Array<ChatMessage>): boolean {
  for (let index = 0; index < previous.length; index += 1) {
    if (previous[index].id !== next[index].id) {
      return false;
    }
  }
  return true;
}

function sameIds(left: Array<ChatMessage>, right: Array<ChatMessage>): boolean {
  if (left.length !== right.length) {
    return false;
  }
  return stablePrefixMatches(left, right);
}
