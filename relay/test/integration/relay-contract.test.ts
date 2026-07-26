import { describe, expect, it } from 'vitest';
import { createJobInputSchema, profileInputSchema, relayEventSchema } from '../../src/contracts.js';

describe('relay public contract bounds', () => {
  it('accepts bounded replay events and rejects raw/unknown payload fields', () => {
    expect(relayEventSchema.safeParse({ seq: 3, type: 'text_delta', delta: 'safe text' }).success).toBe(true);
    expect(relayEventSchema.safeParse({ seq: 3, type: 'text_delta', delta: 'safe text', rawFrame: 'secret' }).success).toBe(false);
    expect(relayEventSchema.safeParse({ seq: 4, type: 'terminal', status: 'failed', code: 'upstream_unavailable', retryable: true, message: 'raw provider body' }).success).toBe(false);
  });

  it('preserves leading, trailing, and whitespace-only stream deltas exactly', () => {
    const leading = relayEventSchema.parse({ seq: 1, type: 'text_delta', delta: ' leading' });
    const trailing = relayEventSchema.parse({ seq: 2, type: 'text_delta', delta: 'trailing ' });
    const whitespace = relayEventSchema.parse({ seq: 3, type: 'reasoning_summary_delta', delta: '  \n\t' });
    expect(leading).toMatchObject({ delta: ' leading' });
    expect(trailing).toMatchObject({ delta: 'trailing ' });
    expect(whitespace).toMatchObject({ delta: '  \n\t' });
  });

  it('requires one stable client turn id and limits replayable request content', () => {
    expect(createJobInputSchema.safeParse({
      clientTurnId: 'ca9548bc-b0a2-4f1e-bcc1-181a52a5b4ce', sessionId: 'ca9548bc-b0a2-4f1e-bcc1-181a52a5b4cf',
      profileKind: 'terra', history: [], input: 'hello', uploadIds: []
    }).success).toBe(true);
    const multiline = createJobInputSchema.parse({
      clientTurnId: 'ca9548bc-b0a2-4f1e-bcc1-181a52a5b4ce', sessionId: 'ca9548bc-b0a2-4f1e-bcc1-181a52a5b4cf',
      profileKind: 'terra', history: [{ role: 'assistant', text: ' prior\n```ts\ncode\n``` ' }], input: ' leading\nnext\t '
    });
    expect(multiline.history[0]?.text).toBe(' prior\n```ts\ncode\n``` ');
    expect(multiline.input).toBe(' leading\nnext\t ');
    expect(createJobInputSchema.safeParse({
      clientTurnId: 'not-a-uuid', sessionId: 'ca9548bc-b0a2-4f1e-bcc1-181a52a5b4cf', profileKind: 'terra', history: [], input: 'hello'
    }).success).toBe(false);
    expect(profileInputSchema.safeParse({
      baseUrl: 'https://provider.example/v1', modelId: 'model', displayName: 'Provider', effort: 'high', apiKey: 'value', apiKeyLength: 5
    }).success).toBe(false);
  });
});
