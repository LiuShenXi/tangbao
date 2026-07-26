import { ModelTokenUsage, TokenUsageSummary } from '../../domain/usage/TokenUsagePolicy';

export interface UsageDisplayRow {
  readonly modelName: string;
  readonly successfulRequests: string;
  readonly inputTokens: string;
  readonly outputTokens: string;
  readonly totalTokens: string;
}

/** The settings surface is intentionally a token record, never a price estimate. */
export function usageDisplayRows(summary: TokenUsageSummary): Array<UsageDisplayRow> {
  return [
    usageDisplayRow('gpt-5.6-sol', summary.sol),
    usageDisplayRow('gpt-5.6-terra', summary.terra),
    usageDisplayRow('grok-4.5', summary.grok)
  ];
}

export function formatTokenCount(value: number): string {
  const safeValue = value > 0 && value < Number.POSITIVE_INFINITY ? Math.floor(value) : 0;
  const digits = safeValue.toString();
  let formatted = '';
  for (let index = 0; index < digits.length; index += 1) {
    if (index > 0 && (digits.length - index) % 3 === 0) {
      formatted += ',';
    }
    formatted += digits[index];
  }
  return formatted;
}

function usageDisplayRow(modelName: string, usage: ModelTokenUsage): UsageDisplayRow {
  return {
    modelName: modelName,
    successfulRequests: '成功请求 ' + formatTokenCount(usage.requestCount) + ' 次',
    inputTokens: '输入 ' + formatTokenCount(usage.inputTokens),
    outputTokens: '输出 ' + formatTokenCount(usage.outputTokens),
    totalTokens: '总计 ' + formatTokenCount(usage.totalTokens)
  };
}
