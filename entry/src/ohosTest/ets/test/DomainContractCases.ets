import { reduceRequestState } from '../../../main/ets/application/RequestStateReducer';
import { ChatMessage } from '../../../main/ets/domain/chat/ChatEntities';
import {
  selectRecentConversationTurns,
  titleFromFirstQuestion
} from '../../../main/ets/domain/chat/ConversationPolicy';
import {
  ModelProfile,
  TERRA_MODEL_PROFILE,
  isReasoningEffort,
  selectModel
} from '../../../main/ets/domain/model/ModelProfile';
import { initialRequestState } from '../../../main/ets/domain/request/RequestState';
import { aggregateTokenUsage } from '../../../main/ets/domain/usage/TokenUsagePolicy';
import { normalizeBaseUrl, normalizeOpenableUrl } from '../../../main/ets/domain/url/UrlPolicy';

export function verifyTwelveTurnBoundary(): void {
  const messages: Array<ChatMessage> = [];
  for (let turn = 1; turn <= 13; turn += 1) {
    messages.push(message('u' + turn, 'user', 'completed', turn * 2, undefined));
    messages.push(message('a' + turn, 'assistant', 'completed', (turn * 2) + 1, turn % 2 === 0 ? 'sol' : 'terra'));
  }

  const history = selectRecentConversationTurns(messages);
  assertCondition(history.length === 24, 'The context window must contain exactly twelve complete turns.');
  assertCondition(history[0].id === 'u2', 'The oldest thirteenth turn must be removed.');
  assertCondition(history[23].id === 'a13', 'The newest turn must be retained.');
}

export function verifyFailedAndIncompleteMessagesAreExcluded(): void {
  const history = selectRecentConversationTurns([
    message('u1', 'user', 'completed', 1, undefined),
    message('a1', 'assistant', 'failed', 2, 'terra'),
    message('u2', 'user', 'completed', 3, undefined),
    message('a2', 'assistant', 'streaming', 4, 'sol'),
    message('u3', 'user', 'completed', 5, undefined),
    message('a3', 'assistant', 'completed', 6, 'sol')
  ]);

  assertCondition(history.length === 2, 'Only complete user/assistant pairs may be sent as history.');
  assertCondition(history[0].id === 'u3' && history[1].id === 'a3', 'Failed and streaming turns must be excluded.');
}

export function verifyMixedModelHistoryIsPreserved(): void {
  const history = selectRecentConversationTurns([
    message('u1', 'user', 'completed', 1, undefined),
    message('a1', 'assistant', 'completed', 2, 'terra'),
    message('u2', 'user', 'completed', 3, undefined),
    message('a2', 'assistant', 'completed', 4, 'sol')
  ]);

  assertCondition(history.length === 4, 'Switching models must not remove earlier turns.');
  assertCondition(history[1].modelKind === 'terra', 'The Terra response must retain its actual model kind.');
  assertCondition(history[3].modelKind === 'sol', 'The Sol response must retain its actual model kind.');
}

export function verifyGraphemeSafeTitles(): void {
  assertCondition(titleFromFirstQuestion('你好世界', 3) === '你好世', 'Chinese characters must count as complete title graphemes.');
  assertCondition(
    titleFromFirstQuestion('A👩🏽‍💻BC', 2) === 'A👩🏽‍💻',
    'A surrogate-pair emoji with modifier and ZWJ must not be split.'
  );
  assertCondition(titleFromFirstQuestion('🇨🇳中国', 1) === '🇨🇳', 'A regional-indicator flag must not be split.');
}

export function verifyReasoningEffortMapping(): void {
  assertCondition(isReasoningEffort('medium'), 'medium must be accepted.');
  assertCondition(isReasoningEffort('high'), 'high must be accepted.');
  assertCondition(isReasoningEffort('xhigh'), 'xhigh must be accepted.');
  assertCondition(!isReasoningEffort('low'), 'low must be rejected.');
  assertCondition(!isReasoningEffort('max'), 'max must be rejected.');
  assertCondition(!isReasoningEffort('ultra'), 'ultra must be rejected.');

  const mediumOnly: ModelProfile = {
    kind: 'terra',
    modelId: 'test-terra',
    displayName: 'Test Terra',
    keyAlias: 'test.alias',
    supportsVision: true,
    supportsWebSearch: true,
    supportedEfforts: ['medium']
  };
  assertCondition(selectModel(mediumOnly, 'medium') !== undefined, 'A supported effort must select the profile and its key alias.');
  assertCondition(selectModel(mediumOnly, 'xhigh') === undefined, 'An unsupported profile effort must be rejected.');
  assertCondition(selectModel(TERRA_MODEL_PROFILE, 'high') !== undefined, 'The default profile must support approved efforts.');
}

export function verifyRequestReducerTransitionsAndIdempotence(): void {
  let state = initialRequestState();
  state = reduceRequestState(state, { kind: 'start', requestId: 'r1' });
  assertCondition(state.phase === 'preparing', 'Start must enter preparing.');
  state = reduceRequestState(state, { kind: 'reasoningStarted', requestId: 'r1' });
  assertCondition(state.phase === 'thinking', 'Reasoning must enter thinking.');
  state = reduceRequestState(state, { kind: 'generationStarted', requestId: 'r1' });
  assertCondition(state.phase === 'streaming' && state.text.length === 0, 'Generation must become visible before the first text delta arrives.');
  state = reduceRequestState(state, { kind: 'textDelta', requestId: 'r1', delta: '答' });
  assertCondition(state.phase === 'streaming' && state.text === '答', 'Text must enter streaming and append once.');
  state = reduceRequestState(state, { kind: 'searchStarted', requestId: 'r1' });
  assertCondition(state.phase === 'searching', 'Search activity must enter searching.');
  state = reduceRequestState(state, {
    kind: 'searchSources',
    requestId: 'r1',
    sources: [{ id: 'source-1', messageId: 'assistant-1', title: 'Source', url: 'https://example.com', domain: 'example.com' }]
  });
  assertCondition(state.sources.length === 1 && state.sources[0].id === 'source-1', 'Search sources must remain in the request state.');
  state = reduceRequestState(state, {
    kind: 'usageReceived',
    requestId: 'r1',
    usage: { inputTokens: 3, outputTokens: 5, totalTokens: 8 }
  });
  assertCondition(state.usage !== undefined && state.usage.totalTokens === 8, 'Usage must be retained before completion.');
  const completed = reduceRequestState(state, { kind: 'completed', requestId: 'r1' });
  assertCondition(completed.phase === 'completed', 'Completion must be terminal.');
  assertCondition(
    reduceRequestState(completed, { kind: 'completed', requestId: 'r1' }) === completed,
    'Repeated completion must be idempotent.'
  );

  let cancelled = reduceRequestState(initialRequestState(), { kind: 'start', requestId: 'r2' });
  cancelled = reduceRequestState(cancelled, { kind: 'cancelled', requestId: 'r2' });
  assertCondition(cancelled.phase === 'cancelled', 'Cancellation must be terminal.');
  assertCondition(
    reduceRequestState(cancelled, { kind: 'cancelled', requestId: 'r2' }) === cancelled,
    'Repeated cancellation must be idempotent.'
  );
  const retried = reduceRequestState(cancelled, { kind: 'retry', requestId: 'r3' });
  assertCondition(retried.phase === 'preparing' && retried.requestId === 'r3' && retried.retryOf === 'r2', 'Retry must create a new request.');
  assertCondition(
    reduceRequestState(retried, { kind: 'retry', requestId: 'r4' }) === retried,
    'Retry while active must be ignored.'
  );

  const failed = reduceRequestState(retried, {
    kind: 'failed',
    requestId: 'r3',
    error: { kind: 'timeout', message: 'Timed out', retryable: true }
  });
  assertCondition(failed.phase === 'failed' && failed.error !== undefined, 'Failure must retain a typed safe error.');
  assertCondition(
    reduceRequestState(failed, { kind: 'textDelta', requestId: 'r3', delta: 'ignored' }) === failed,
    'Terminal states must ignore late stream events.'
  );
  assertCondition(
    reduceRequestState(failed, {
      kind: 'failed',
      requestId: 'r3',
      error: { kind: 'timeout', message: 'Timed out', retryable: true }
    }) === failed,
    'Repeated failure must be idempotent.'
  );
  assertCondition(
    reduceRequestState(failed, { kind: 'completed', requestId: 'r3' }) === failed,
    'A failed request must not be completed by a late event.'
  );
  assertCondition(
    reduceRequestState(failed, { kind: 'cancelled', requestId: 'r3' }) === failed,
    'A failed request must not be cancelled by a late event.'
  );

  const activeStates = [
    reduceRequestState(initialRequestState(), { kind: 'start', requestId: 'cancel-preparing' }),
    reduceRequestState(
      reduceRequestState(initialRequestState(), { kind: 'start', requestId: 'cancel-thinking' }),
      { kind: 'reasoningStarted', requestId: 'cancel-thinking' }
    ),
    reduceRequestState(
      reduceRequestState(initialRequestState(), { kind: 'start', requestId: 'cancel-streaming' }),
      { kind: 'textDelta', requestId: 'cancel-streaming', delta: 'x' }
    ),
    reduceRequestState(
      reduceRequestState(initialRequestState(), { kind: 'start', requestId: 'cancel-searching' }),
      { kind: 'searchStarted', requestId: 'cancel-searching' }
    )
  ];
  for (let index = 0; index < activeStates.length; index += 1) {
    const active = activeStates[index];
    const wasCancelled = reduceRequestState(active, { kind: 'cancelled', requestId: active.requestId });
    assertCondition(wasCancelled.phase === 'cancelled', 'Every active phase must be cancellable.');
  }
  const reset = reduceRequestState(completed, { kind: 'reset' });
  assertCondition(reset.phase === 'idle' && reset.text === '' && reset.sources.length === 0, 'Reset must return the initial state.');
}

export function verifyTokenAggregation(): void {
  const summary = aggregateTokenUsage([
    withUsage(message('a1', 'assistant', 'completed', 1, 'terra'), 2, 3, 5),
    withUsage(message('a2', 'assistant', 'completed', 2, 'sol'), 7, 11, 18),
    withUsage(message('a3', 'assistant', 'failed', 3, 'terra'), 100, 100, 200),
    withUsage(message('u1', 'user', 'completed', 4, undefined), 1, 1, 2),
    withUsage(message('a4', 'assistant', 'completed', 5, 'terra'), -1, NaN, Number.POSITIVE_INFINITY)
  ]);
  assertCondition(summary.requestCount === 3, 'Only completed assistant responses are requests.');
  assertCondition(summary.inputTokens === 9 && summary.outputTokens === 14 && summary.totalTokens === 23, 'Totals must aggregate completed responses.');
  assertCondition(summary.terra.requestCount === 2 && summary.terra.totalTokens === 5, 'Terra usage must be grouped separately.');
  assertCondition(summary.sol.requestCount === 1 && summary.sol.totalTokens === 18, 'Sol usage must be grouped separately.');
}

export function verifyUrlSchemesAndNormalization(): void {
  const secure = normalizeOpenableUrl(' HTTPS://Example.COM/v1/// ');
  assertCondition(secure.valid && secure.value === 'https://example.com/v1', 'HTTPS URLs must be normalised.');
  assertCondition(normalizeOpenableUrl('http://example.com').valid, 'HTTP is an openable external link.');
  const ipv6 = normalizeOpenableUrl('https://[2001:DB8::1]:443/');
  assertCondition(ipv6.valid && ipv6.value === 'https://[2001:db8::1]', 'IPv6 links must be normalised safely.');
  assertCondition(!normalizeOpenableUrl('javascript:alert(1)').valid, 'javascript URLs must be rejected.');
  assertCondition(!normalizeOpenableUrl('data:text/plain,unsafe').valid, 'data URLs must be rejected.');
  assertCondition(!normalizeOpenableUrl('file:///private/file').valid, 'file URLs must be rejected.');
  assertCondition(!normalizeOpenableUrl('https://example.com:65536').valid, 'Out-of-range ports must be rejected.');
  assertCondition(!normalizeOpenableUrl('https://example.com\\unsafe').valid, 'Backslash authorities must be rejected.');
  assertCondition(!normalizeOpenableUrl('https://-example.com').valid, 'Malformed hostname labels must be rejected.');
  assertCondition(!normalizeBaseUrl('http://localhost:8080').valid, 'Configured base URLs must require HTTPS by default.');
  assertCondition(!normalizeBaseUrl('https://api.example.com/v1?redirect=bad').valid, 'Base URLs must not contain a query string.');
  assertCondition(!normalizeBaseUrl('https://api.example.com/v1#fragment').valid, 'Base URLs must not contain a fragment.');
  const local = normalizeBaseUrl('http://LOCALHOST:8080///', true);
  assertCondition(local.valid && local.value === 'http://localhost:8080', 'Explicit development HTTP must still normalise safely.');
  const shortLocal = normalizeBaseUrl('http://a/', true);
  assertCondition(shortLocal.valid && shortLocal.value === 'http://a', 'Trailing slashes must be removed from short HTTP hosts too.');
}

function message(
  id: string,
  role: 'user' | 'assistant',
  status: 'pending' | 'streaming' | 'completed' | 'failed' | 'cancelled',
  createdAt: number,
  modelKind: 'terra' | 'sol' | undefined
): ChatMessage {
  return {
    id: id,
    sessionId: 'session',
    role: role,
    text: id,
    status: status,
    modelKind: modelKind,
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0,
    createdAt: createdAt,
    updatedAt: createdAt
  };
}

function withUsage(messageValue: ChatMessage, inputTokens: number, outputTokens: number, totalTokens: number): ChatMessage {
  messageValue.inputTokens = inputTokens;
  messageValue.outputTokens = outputTokens;
  messageValue.totalTokens = totalTokens;
  return messageValue;
}

function assertCondition(condition: boolean, description: string): void {
  if (!condition) {
    throw new Error(description);
  }
}

export interface DomainContractCase {
  name: string;
  verify: () => void;
}

/** The Node runner and on-device Hypium suite execute this exact case list. */
export const DOMAIN_CONTRACT_CASES: Array<DomainContractCase> = [
  { name: 'keeps exactly the newest twelve complete conversation turns', verify: verifyTwelveTurnBoundary },
  { name: 'excludes failed and incomplete messages from request history', verify: verifyFailedAndIncompleteMessagesAreExcluded },
  { name: 'preserves mixed-model history semantics', verify: verifyMixedModelHistoryIsPreserved },
  { name: 'truncates Chinese and emoji titles by complete graphemes', verify: verifyGraphemeSafeTitles },
  { name: 'accepts only approved reasoning efforts', verify: verifyReasoningEffortMapping },
  { name: 'owns reducer transitions, terminal idempotence, and retries', verify: verifyRequestReducerTransitionsAndIdempotence },
  { name: 'aggregates successful response tokens by model', verify: verifyTokenAggregation },
  { name: 'normalizes only allowed URL schemes', verify: verifyUrlSchemesAndNormalization }
];
