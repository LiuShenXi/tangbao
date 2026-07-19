import { ChatMessage, TokenUsage } from '../chat/ChatEntities';
import { ModelKind } from '../model/ModelProfile';

export interface ModelTokenUsage extends TokenUsage {
  modelKind: ModelKind;
  requestCount: number;
}

export interface TokenUsageSummary extends TokenUsage {
  requestCount: number;
  terra: ModelTokenUsage;
  sol: ModelTokenUsage;
}

export function emptyTokenUsageSummary(): TokenUsageSummary {
  const terra = emptyModelTokenUsage('terra');
  const sol = emptyModelTokenUsage('sol');
  return {
    requestCount: 0,
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0,
    terra: terra,
    sol: sol
  };
}

/**
 * Aggregates only completed assistant responses. The total supplied by a
 * successful provider response is retained where present, while malformed
 * negative values are clamped at the domain boundary.
 */
export function aggregateTokenUsage(messages: Array<ChatMessage>): TokenUsageSummary {
  const summary = emptyTokenUsageSummary();
  const terra = summary.terra;
  const sol = summary.sol;

  for (let index = 0; index < messages.length; index += 1) {
    const message = messages[index];
    if (message.role !== 'assistant' || message.status !== 'completed' || message.modelKind === undefined) {
      continue;
    }

    const target = message.modelKind === 'terra' ? terra : sol;
    target.requestCount += 1;
    target.inputTokens += nonNegative(message.inputTokens);
    target.outputTokens += nonNegative(message.outputTokens);
    target.totalTokens += nonNegative(message.totalTokens);
  }

  summary.requestCount = terra.requestCount + sol.requestCount;
  summary.inputTokens = terra.inputTokens + sol.inputTokens;
  summary.outputTokens = terra.outputTokens + sol.outputTokens;
  summary.totalTokens = terra.totalTokens + sol.totalTokens;
  return summary;
}

function emptyModelTokenUsage(modelKind: ModelKind): ModelTokenUsage {
  return {
    modelKind: modelKind,
    requestCount: 0,
    inputTokens: 0,
    outputTokens: 0,
    totalTokens: 0
  };
}

function nonNegative(value: number | undefined): number {
  return value !== undefined && value > 0 && value < Number.POSITIVE_INFINITY ? value : 0;
}
