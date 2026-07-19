import { ChatMessage, ChatSession } from '../../domain/chat/ChatEntities';
import { ChatRepositoryPort } from '../../domain/ports/ChatPorts';
import { TokenUsageSummary, aggregateTokenUsage } from '../../domain/usage/TokenUsagePolicy';

/**
 * The minimum read boundary needed for settings usage. It intentionally does
 * not expose SQL rows, credentials, or a mutable repository implementation.
 */
export interface UsageHistoryReader {
  listSessions(): Promise<Array<ChatSession>>;
  listMessages(sessionId: string): Promise<Array<ChatMessage>>;
}

/** Settings consumes a completed-response projection, never provider payloads. */
export interface UsageStatisticsPort {
  loadSummary(): Promise<TokenUsageSummary>;
}

/**
 * ArkTS keeps interface conformance explicit at application boundaries. This
 * adapter prevents Settings reporting from widening into the whole repository
 * contract or leaking persistence implementation details.
 */
export class RepositoryUsageHistoryReader implements UsageHistoryReader {
  private readonly repository: ChatRepositoryPort;

  constructor(repository: ChatRepositoryPort) {
    this.repository = repository;
  }

  async listSessions(): Promise<Array<ChatSession>> {
    return await this.repository.listSessions();
  }

  async listMessages(sessionId: string): Promise<Array<ChatMessage>> {
    return await this.repository.listMessages(sessionId);
  }
}

/**
 * A small application adapter over local persisted messages. Aggregation rules
 * remain single-sourced in TokenUsagePolicy so this reader cannot accidentally
 * count drafts, failures, or provider-side price estimates.
 */
export class LocalUsageStatistics implements UsageStatisticsPort {
  private readonly history: UsageHistoryReader;

  constructor(history: UsageHistoryReader) {
    this.history = history;
  }

  async loadSummary(): Promise<TokenUsageSummary> {
    const sessions = await this.history.listSessions();
    const messages: Array<ChatMessage> = [];
    for (let index = 0; index < sessions.length; index += 1) {
      const sessionMessages = await this.history.listMessages(sessions[index].id);
      for (let messageIndex = 0; messageIndex < sessionMessages.length; messageIndex += 1) {
        messages.push(sessionMessages[messageIndex]);
      }
    }
    return aggregateTokenUsage(messages);
  }
}
