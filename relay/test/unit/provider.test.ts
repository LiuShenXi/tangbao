import { describe, expect, it } from 'vitest';
import { ProviderEventDecoder, SseFrameTooLargeError, SseTruncatedError, sseDataFrames } from '../../src/provider.js';

async function* chunks(...values: string[]): AsyncGenerator<Uint8Array> {
  for (const value of values) {
    await Promise.resolve();
    yield new TextEncoder().encode(value);
  }
}

function sequenceFromJson(value: string): number | undefined {
  const parsed: unknown = JSON.parse(value);
  if (typeof parsed !== 'object' || parsed === null || !('sequence' in parsed)) return undefined;
  return typeof parsed.sequence === 'number' ? parsed.sequence : undefined;
}

describe('provider decoder', () => {
  it('suppresses raw reasoning-like deltas while retaining typed phase progress', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({ type: 'response.reasoning.delta', delta: 'private chain of thought' }))).toEqual([]);
    expect(decoder.decode(JSON.stringify({ type: 'response.reasoning_summary_text.delta', delta: 'Checks the supplied facts.' }))).toEqual([
      { type: 'phase', phase: 'reasoning' }
    ]);
    expect(decoder.decode(JSON.stringify({ type: 'response.output_text.delta', delta: 'Answer' }))).toEqual([
      { type: 'phase', phase: 'generating' },
      { type: 'text_delta', delta: 'Answer' }
    ]);
  });

  it('projects only a bounded structured web-search query and never provider payloads', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({
      type: 'response.web_search_call.in_progress',
      action: { query: '2026 年 HarmonyOS 新特性' },
      arbitraryPayload: 'must not escape'
    }))).toEqual([
      { type: 'phase', phase: 'searching' },
      { type: 'tool_activity', kind: 'webSearch', status: 'started', displayText: '正在搜索：2026 年 HarmonyOS 新特性' }
    ]);

    expect(decoder.decode(JSON.stringify({
      type: 'response.web_search_call.in_progress',
      action: { query: 'https://private.example/raw-provider-frame' }
    }))).toEqual([
      { type: 'tool_activity', kind: 'webSearch', status: 'started', displayText: '正在搜索网络' }
    ]);
    expect(decoder.decode(JSON.stringify({
      type: 'response.web_search_call.in_progress',
      query: 'x'.repeat(161)
    }))).toEqual([
      { type: 'tool_activity', kind: 'webSearch', status: 'started', displayText: '正在搜索网络' }
    ]);
  });

  it('reports completed web search with its bounded source count', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({
      type: 'response.web_search_call.completed',
      sources: [
        { title: 'One', url: 'https://example.com/one' },
        { title: 'Two', url: 'https://example.com/two' }
      ]
    }))).toEqual([
      { type: 'tool_activity', kind: 'webSearch', status: 'completed', displayText: '网络搜索完成，找到 2 个来源' },
      { type: 'sources', sources: [
        { title: 'One', url: 'https://example.com/one' },
        { title: 'Two', url: 'https://example.com/two' }
      ] }
    ]);
  });

  it('handles split SSE data frames without retaining raw malformed input', async () => {
    const frames: string[] = [];
    for await (const frame of sseDataFrames(chunks('event: message\nda', 'ta: {"type":"response.completed"}\n', '\n'))) frames.push(frame);
    expect(frames).toEqual(['{"type":"response.completed"}']);
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(frames[0] ?? '')).toEqual([{ type: 'terminal', status: 'completed' }]);
  });

  it('identifies a clean close with an incomplete SSE frame without retaining its contents', async () => {
    const frames = sseDataFrames(chunks('data: {"type":"response.output_text.delta"'));
    await expect(frames.next()).rejects.toBeInstanceOf(SseTruncatedError);
  });

  it('accepts a production-scale response.completed frame larger than the former 64 KiB limit', async () => {
    const terminal = JSON.stringify({
      type: 'response.completed',
      response: { usage: { input_tokens: 3, output_tokens: 5, total_tokens: 8 } },
      providerMetadata: 'x'.repeat(65 * 1_024)
    });
    const frames: string[] = [];
    for await (const frame of sseDataFrames(chunks(`data: ${terminal}\n\n`))) frames.push(frame);

    expect(Buffer.byteLength(frames[0] ?? '', 'utf8')).toBeGreaterThan(64 * 1_024);
    expect(new ProviderEventDecoder().decode(frames[0] ?? '')).toEqual([
      { type: 'terminal', status: 'completed', inputTokens: 3, outputTokens: 5, totalTokens: 8 }
    ]);
  });

  it('keeps ordered valid frames when one network chunk contains more than the unfinished-buffer cap', async () => {
    const frame = (sequence: number): string => JSON.stringify({
      type: 'response.completed', sequence, providerMetadata: 'x'.repeat(400 * 1_024)
    });
    const frames: string[] = [];
    for await (const value of sseDataFrames(chunks(`data: ${frame(1)}\n\ndata: ${frame(2)}\n\ndata: ${frame(3)}\n\n`))) {
      frames.push(value);
    }

    expect(frames).toHaveLength(3);
    expect(frames.map(sequenceFromJson)).toEqual([1, 2, 3]);
  });

  it('rejects an even larger complete frame using a fixed decoder error', async () => {
    const oversized = `data: {"type":"response.completed","providerMetadata":"${'x'.repeat(513 * 1_024)}"}\n\n`;
    const frames = sseDataFrames(chunks(oversized));
    await expect(frames.next()).rejects.toBeInstanceOf(SseFrameTooLargeError);
  });

  it('maps provider failures to fixed categories rather than provider text', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({ type: 'response.failed', error: { message: 'raw key marker should not escape' } }))).toEqual([
      { type: 'terminal', status: 'failed', code: 'upstream_protocol_error', retryable: true }
    ]);
  });

  it('accepts only an explicit output-text completion plus DONE as a compatibility terminal', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({ type: 'response.output_text.delta', delta: 'Complete answer' }))).toEqual([
      { type: 'phase', phase: 'generating' },
      { type: 'text_delta', delta: 'Complete answer' }
    ]);
    expect(decoder.decode(JSON.stringify({ type: 'response.output_text.done', text: 'Complete answer' }))).toEqual([]);
    expect(decoder.decode('[DONE]')).toEqual([]);
    expect(decoder.finish()).toEqual([{ type: 'terminal', status: 'completed' }]);

    const incomplete = new ProviderEventDecoder();
    incomplete.decode(JSON.stringify({ type: 'response.output_text.delta', delta: 'Partial answer' }));
    incomplete.decode('[DONE]');
    expect(incomplete.finish()).toEqual([]);
  });
});
