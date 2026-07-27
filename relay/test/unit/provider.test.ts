import { describe, expect, it } from 'vitest';
import { ProviderEventDecoder, sseDataFrames } from '../../src/provider.js';

async function* chunks(...values: string[]): AsyncGenerator<Uint8Array> {
  for (const value of values) {
    await Promise.resolve();
    yield new TextEncoder().encode(value);
  }
}

describe('provider decoder', () => {
  it('persists only explicit safe reasoning summaries and normal output', () => {
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(JSON.stringify({ type: 'response.reasoning.delta', delta: 'private chain of thought' }))).toEqual([]);
    expect(decoder.decode(JSON.stringify({ type: 'response.reasoning_summary_text.delta', delta: 'Checks the supplied facts.' }))).toEqual([
      { type: 'phase', phase: 'reasoning' },
      { type: 'reasoning_summary_delta', delta: 'Checks the supplied facts.' }
    ]);
    expect(decoder.decode(JSON.stringify({ type: 'response.output_text.delta', delta: 'Answer' }))).toEqual([
      { type: 'phase', phase: 'generating' },
      { type: 'text_delta', delta: 'Answer' }
    ]);
  });

  it('handles split SSE data frames without retaining raw malformed input', async () => {
    const frames: string[] = [];
    for await (const frame of sseDataFrames(chunks('event: message\nda', 'ta: {"type":"response.completed"}\n', '\n'))) frames.push(frame);
    expect(frames).toEqual(['{"type":"response.completed"}']);
    const decoder = new ProviderEventDecoder();
    expect(decoder.decode(frames[0] ?? '')).toEqual([{ type: 'terminal', status: 'completed' }]);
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
