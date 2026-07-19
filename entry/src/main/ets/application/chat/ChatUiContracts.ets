import { ChatMessage, ChatSession, SearchSource } from '../../domain/chat/ChatEntities';
import { ReasoningEffort } from '../../domain/model/ModelProfile';
import { RequestPhase } from '../../domain/request/RequestState';
import { normalizeOpenableUrl } from '../../domain/url/UrlPolicy';

/** Fixed, local starters. Selecting one must never invoke the network. */
export const CHAT_SUGGESTIONS: Array<string> = [
  '帮我分析一张图片',
  '查询近期信息',
  '帮我进行文字创作',
  '帮我比较两个选择'
];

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

/** Active replies use incremental parsing; terminal replies always receive a full parse. */
export function markdownRenderPlan(message: ChatMessage): MarkdownRenderPlan {
  const streaming = message.status === 'streaming';
  return {
    content: safeMarkdownContent(message.text),
    isInputEnded: !streaming,
    incrementalAnalysis: streaming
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

/** The viewport stays still while the reader is above the newest answer. */
export function shouldAutoScroll(isPinnedToBottom: boolean, userJustSent: boolean, change: ChatListChange): boolean {
  return userJustSent || (isPinnedToBottom && change.kind !== 'none');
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

export function effortLabel(effort: ReasoningEffort): string {
  if (effort === 'high') {
    return '深入';
  }
  if (effort === 'xhigh') {
    return '最高';
  }
  return '标准';
}

export function displayModel(kind: 'terra' | 'sol' | undefined): string {
  return kind === 'sol' ? 'Sol · 强力' : 'Terra · 日常';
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

export function canRestartMessage(message: ChatMessage): boolean {
  return message.role === 'assistant' && (
    message.status === 'completed' || message.status === 'failed' ||
    message.status === 'cancelled' || message.status === 'interrupted'
  );
}

export function safeLinkForOpen(value: string): string | undefined {
  const normalized = normalizeOpenableUrl(value);
  return normalized.valid ? normalized.value : undefined;
}

export function genericChatError(): string {
  return '本次回答没有完成，请重试。';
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
