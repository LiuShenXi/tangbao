import { afterEach, describe, expect, it, vi } from 'vitest';
import { JsonSafeLogger, type SafeDiagnostic } from '../../src/logging.js';

afterEach(() => {
  vi.restoreAllMocks();
});

describe('safe worker diagnostics', () => {
  it('projects terminal aggregates and discards untyped raw fields', () => {
    const write = vi.spyOn(process.stdout, 'write').mockImplementation(() => true);
    const logger = new JsonSafeLogger();

    logger.emit({
      event: 'job_terminal',
      modelKind: 'terra',
      terminalStatus: 'failed',
      code: 'upstream_unavailable',
      durationMs: 61_001,
      claimedToFirstSearchCompletedMs: 4_843,
      eventCount: 4,
      eventType: 'terminal',
      rawProviderBody: 'provider body must never be logged',
      upstreamUrl: 'https://provider.example/v1/responses',
      headers: 'Authorization: Bearer must-not-escape'
    } as unknown as SafeDiagnostic);

    expect(write).toHaveBeenCalledTimes(1);
    const line = write.mock.calls[0]?.[0];
    expect(JSON.parse(String(line))).toEqual({
      event: 'job_terminal',
      modelKind: 'terra',
      code: 'upstream_unavailable',
      durationMs: 61_001,
      claimedToFirstSearchCompletedMs: 4_843,
      eventCount: 4,
      eventType: 'terminal',
      terminalStatus: 'failed'
    });
    expect(String(line)).not.toContain('provider body');
    expect(String(line)).not.toContain('provider.example');
    expect(String(line)).not.toContain('Bearer');
  });

  it('accepts the seven-day PostgreSQL queue-age bound and rejects invalid durations', () => {
    const write = vi.spyOn(process.stdout, 'write').mockImplementation(() => true);
    const logger = new JsonSafeLogger();

    logger.emit({ event: 'job_terminal', terminalStatus: 'completed', queuedToClaimedMs: 7 * 86_400_000 });
    logger.emit({ event: 'job_terminal', terminalStatus: 'completed', claimedToFirstTextMs: Number.POSITIVE_INFINITY });
    logger.emit({ event: 'job_terminal', terminalStatus: 'completed', claimedToFirstTextMs: 86_400_001 });
    logger.emit({ event: 'job_terminal', terminalStatus: 'completed', claimedToFirstSearchCompletedMs: 86_400_001 });
    logger.emit({ event: 'job_terminal', terminalStatus: 'completed', queuedToClaimedMs: (7 * 86_400_000) + 1 });
    logger.emit({ event: 'job_claimed', claimedToFirstTextMs: 1 });

    expect(write).toHaveBeenCalledTimes(1);
    expect(JSON.parse(String(write.mock.calls[0]?.[0]))).toEqual({
      event: 'job_terminal', terminalStatus: 'completed', queuedToClaimedMs: 7 * 86_400_000
    });
  });
});
