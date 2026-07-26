import { LocalUsageStatistics, UsageHistoryReader } from '../../../main/ets/application/usage/UsageStatistics';
import { formatTokenCount, usageDisplayRows } from '../../../main/ets/application/usage/UsagePresentation';
import { ChatMessage, ChatSession } from '../../../main/ets/domain/chat/ChatEntities';

class FakeUsageHistory implements UsageHistoryReader {
  readonly calls: Array<string> = [];

  async listSessions(): Promise<Array<ChatSession>> {
    this.calls.push('sessions');
    return [
      { id: 'older', title: 'older', modelKind: 'terra', createdAt: 1, updatedAt: 1 },
      { id: 'newer', title: 'newer', modelKind: 'sol', createdAt: 2, updatedAt: 2 }
    ];
  }

  async listMessages(sessionId: string): Promise<Array<ChatMessage>> {
    this.calls.push(sessionId);
    if (sessionId === 'older') {
      return [
        response('terra-completed', 'assistant', 'completed', 'terra', 12, 24, 36),
        response('terra-failed', 'assistant', 'failed', 'terra', 99, 99, 198)
      ];
    }
    return [
      response('sol-completed', 'assistant', 'completed', 'sol', 7, 9, 16),
      response('sol-missing-usage', 'assistant', 'completed', 'sol', undefined, undefined, undefined),
      response('user', 'user', 'completed', undefined, 1, 2, 3)
    ];
  }
}

export async function verifySettingsUsageReadsLocalCompletedResponses(): Promise<void> {
  const history = new FakeUsageHistory();
  const summary = await new LocalUsageStatistics(history).loadSummary();
  assertCondition(history.calls.join(',') === 'sessions,older,newer', 'Usage reads every local session through the narrow history boundary.');
  assertCondition(summary.requestCount === 3, 'Each completed assistant answer counts as one successful request.');
  assertCondition(summary.terra.requestCount === 1 && summary.terra.inputTokens === 12 && summary.terra.totalTokens === 36, 'Terra totals must omit failed responses.');
  assertCondition(summary.sol.requestCount === 2 && summary.sol.inputTokens === 7 && summary.sol.outputTokens === 9 && summary.sol.totalTokens === 16, 'Missing final usage stays zero without excluding a successful Sol response.');
}

export async function verifySettingsUsagePresentationHasNoPriceEstimate(): Promise<void> {
  const summary = await new LocalUsageStatistics(new FakeUsageHistory()).loadSummary();
  const rows = usageDisplayRows(summary);
  assertCondition(rows.length === 3 && rows[0].modelName === 'gpt-5.6-sol' && rows[1].modelName === 'gpt-5.6-terra' && rows[2].modelName === 'grok-4.5', 'Usage presentation must include all default model IDs.');
  if (rows.length === 3) {
    return;
  }
  assertCondition(rows.length === 2 && rows[0].modelName === 'Terra' && rows[1].modelName === 'Sol', 'Usage presentation must retain the fixed Terra/Sol order.');
  assertCondition(rows[0].successfulRequests === '成功请求 1 次' && rows[1].totalTokens === '总计 16', 'Usage labels must present successful request counts and total tokens.');
  assertCondition(formatTokenCount(1234567) === '1,234,567' && formatTokenCount(-1) === '0', 'Token formatting must group safe integer totals without pricing.');
}

function response(
  id: string,
  role: 'user' | 'assistant',
  status: 'pending' | 'streaming' | 'completed' | 'failed' | 'cancelled' | 'interrupted',
  modelKind: 'terra' | 'sol' | undefined,
  inputTokens: number | undefined,
  outputTokens: number | undefined,
  totalTokens: number | undefined
): ChatMessage {
  return {
    id: id,
    sessionId: id.indexOf('terra') >= 0 ? 'older' : 'newer',
    role: role,
    text: id,
    status: status,
    modelKind: modelKind,
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    totalTokens: totalTokens,
    createdAt: 1,
    updatedAt: 1
  };
}

function assertCondition(condition: boolean, description: string): void {
  if (!condition) {
    throw new Error(description);
  }
}

export interface UsageStatisticsContractCase {
  name: string;
  verify: () => Promise<void>;
}

export const USAGE_STATISTICS_CONTRACT_CASES: Array<UsageStatisticsContractCase> = [
  { name: 'aggregates completed local responses for settings usage', verify: verifySettingsUsageReadsLocalCompletedResponses },
  { name: 'formats Terra and Sol token records without price estimates', verify: verifySettingsUsagePresentationHasNoPriceEstimate }
];
