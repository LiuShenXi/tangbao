import { afterEach, describe, expect, it, vi } from 'vitest';
import type { RelayConfig } from '../../src/config.js';
import type { RelayEvent, RelayEventWithoutSequence } from '../../src/contracts.js';
import type { UpstreamEgress } from '../../src/egress.js';
import type { JobService } from '../../src/jobs.js';
import type { SafeDiagnostic, SafeLogger } from '../../src/logging.js';
import type { EncryptedUploadStore } from '../../src/uploads.js';
import { RELAY_ASSISTANT_INSTRUCTIONS, RelayWorker } from '../../src/worker-service.js';

afterEach(() => {
  vi.useRealTimers();
});

describe('relay worker stream policy', () => {
  it('sends the exact direct-image Markdown instruction on the active relay request', async () => {
    const { payloads, worker } = createWorker(chunks('data: {"type":"response.completed"}\n\n'));

    await worker.runOne();

    expect(payloads).toHaveLength(1);
    expect(payloads[0]).toMatchObject({ instructions: RELAY_ASSISTANT_INSTRUCTIONS });
    expect(RELAY_ASSISTANT_INSTRUCTIONS).toContain('![简短说明](https://直接图片资源)');
    expect(RELAY_ASSISTANT_INSTRUCTIONS).toContain('普通 Markdown 链接');
  });

  it('keeps a stream open beyond one minute when a lease monitor query briefly fails', async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2030-01-01T00:00:00.000Z'));
    let releaseCompletion: (() => void) | undefined;
    const completion = new Promise<void>((resolve) => { releaseCompletion = resolve; });
    let upstreamSignal: AbortSignal | undefined;
    const logs: SafeDiagnostic[] = [];
    let sequence = 0;
    const append = vi.fn((_jobId: string, event: RelayEventWithoutSequence): Promise<RelayEvent> => (
      Promise.resolve({ ...event, seq: ++sequence } as RelayEvent)
    ));
    const jobs = {
      claim: vi.fn().mockResolvedValue({
        id: '00000000-0000-4000-8000-000000000001',
        profileKind: 'terra',
        profileRevision: 1,
        queuedToClaimedMs: 123,
        snapshot: {
          input: 'safe input', history: [], uploadIds: [],
          profile: { kind: 'terra', baseUrl: 'https://provider.example/v1', modelId: 'model', displayName: 'Test', effort: 'medium', revision: 1, keyConfigured: true, apiKey: 'test-only' }
        }
      }),
      cancellationRequested: vi.fn().mockResolvedValue(false),
      append,
      markUpstreamStarted: vi.fn().mockResolvedValue(true),
      heartbeat: vi.fn().mockRejectedValueOnce(new Error('transient database failure')).mockResolvedValue(true),
      releaseLease: vi.fn().mockResolvedValue(undefined),
      terminal: vi.fn(),
      ownsLease: vi.fn().mockResolvedValue(true)
    } as unknown as JobService;
    const body = {
      cancel: (): Promise<void> => Promise.resolve(),
      async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
        yield new TextEncoder().encode('data: {"type":"response.output_text.delta","delta":"raw response text"}\n\n');
        await completion;
        yield new TextEncoder().encode('data: {"type":"response.completed"}\n\n');
      }
    };
    const egress = {
      openResponses: vi.fn((_baseUrl: string, _apiKey: string, _payload: unknown, _jobId: string, signal: AbortSignal) => {
        upstreamSignal = signal;
        return Promise.resolve({ response: { status: 200, body }, close: (): Promise<void> => Promise.resolve() });
      })
    } as unknown as UpstreamEgress;
    const logger: SafeLogger = { emit: (event) => logs.push(event) };
    const worker = new RelayWorker(
      jobs,
      { readForJob: vi.fn().mockResolvedValue([]) } as unknown as EncryptedUploadStore,
      egress,
      { leaseMs: 9_000, jobMaxMs: 30 * 60 * 1_000 } as RelayConfig,
      logger
    );

    const running = worker.runOne();
    await settle();
    expect(upstreamSignal).toBeDefined();
    await vi.advanceTimersByTimeAsync(61_000);
    await settle();
    expect(upstreamSignal?.aborted).toBe(false);
    expect(logs).toContainEqual({ event: 'job_monitor_failed', modelKind: 'terra', code: 'lease_monitor_failed' });

    releaseCompletion?.();
    await running;

    expect(logs).toContainEqual({
      event: 'job_terminal',
      modelKind: 'terra',
      durationMs: 61_000,
      eventCount: 4,
      queuedToClaimedMs: 123,
      claimedToUpstreamHeadersMs: 0,
      claimedToFirstNormalizedEventMs: 0,
      claimedToFirstTextMs: 0,
      eventType: 'terminal',
      terminalStatus: 'completed'
    });
    const terminal = logs.find((event) => event.event === 'job_terminal');
    expect(terminal).not.toHaveProperty('claimedToFirstReasoningMs');
    expect(terminal).not.toHaveProperty('claimedToFirstSearchMs');
    expect(terminal).not.toHaveProperty('claimedToFirstSearchCompletedMs');
    expect(JSON.stringify(logs)).not.toContain('raw response text');
  });

  it('records deterministic queue, header, normalized, reasoning, search, and text timings', async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2030-01-02T00:00:00.000Z'));
    const { logs, worker } = createWorker({
      cancel: (): Promise<void> => Promise.resolve(),
      async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
        await delay(11);
        yield new TextEncoder().encode('data: {"type":"response.reasoning_summary_text.delta","delta":"safe summary"}\n\n');
        await delay(13);
        yield new TextEncoder().encode('data: {"type":"response.web_search_call.in_progress"}\n\n');
        await delay(20);
        yield new TextEncoder().encode('data: {"type":"response.web_search_call.completed"}\n\n');
        await delay(17);
        yield new TextEncoder().encode('data: {"type":"response.output_text.delta","delta":"safe answer"}\n\n');
        yield new TextEncoder().encode('data: {"type":"response.completed"}\n\n');
      }
    }, undefined, undefined, 7);

    const running = worker.runOne();
    await settle();
    await vi.advanceTimersByTimeAsync(61);
    await running;

    expect(logs).toContainEqual({
      event: 'job_terminal',
      modelKind: 'terra',
      durationMs: 61,
      // The typed reasoning phase remains observable, but the provider's raw
      // reasoning-summary delta is intentionally never normalized or stored.
      eventCount: 8,
      queuedToClaimedMs: 7,
      claimedToUpstreamHeadersMs: 0,
      claimedToFirstNormalizedEventMs: 11,
      claimedToFirstReasoningMs: 11,
      claimedToFirstSearchMs: 24,
      claimedToFirstSearchCompletedMs: 44,
      claimedToFirstTextMs: 61,
      eventType: 'terminal',
      terminalStatus: 'completed'
    });
    expect(JSON.stringify(logs)).not.toContain('safe summary');
    expect(JSON.stringify(logs)).not.toContain('safe answer');
  });

  it('records the first search activity when a provider sends completion without an in-progress phase', async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2030-01-03T00:00:00.000Z'));
    const { logs, worker } = createWorker({
      cancel: (): Promise<void> => Promise.resolve(),
      async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
        await delay(11);
        yield new TextEncoder().encode('data: {"type":"response.web_search_call.completed"}\n\n');
        yield new TextEncoder().encode('data: {"type":"response.completed"}\n\n');
      }
    }, undefined, undefined, 7 * 86_400_000);

    const running = worker.runOne();
    await settle();
    await vi.advanceTimersByTimeAsync(11);
    await running;

    expect(logs).toContainEqual({
      event: 'job_terminal',
      modelKind: 'terra',
      durationMs: 11,
      eventCount: 3,
      queuedToClaimedMs: 7 * 86_400_000,
      claimedToUpstreamHeadersMs: 0,
      claimedToFirstNormalizedEventMs: 11,
      claimedToFirstSearchMs: 11,
      claimedToFirstSearchCompletedMs: 11,
      eventType: 'terminal',
      terminalStatus: 'completed'
    });
  });

  it('writes a fixed sse_truncated failure for a clean close with a partial SSE frame', async () => {
    const { jobs, logs, worker } = createWorker({
      cancel: (): Promise<void> => Promise.resolve(),
      async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
        await Promise.resolve();
        yield new TextEncoder().encode('data: {"type":"response.output_text.delta"');
      }
    });

    await worker.runOne();

    expect(jobs.terminal).toHaveBeenCalledWith(
      '00000000-0000-4000-8000-000000000001',
      'failed',
      { code: 'sse_truncated', retryable: true }
    );
    expect(JSON.stringify(logs)).not.toContain('response.output_text.delta');
  });

  it('writes a fixed sse_frame_too_large failure without retaining oversized provider content', async () => {
    const privateMarker = 'oversized-provider-content-must-not-escape';
    const { jobs, logs, worker } = createWorker({
      cancel: (): Promise<void> => Promise.resolve(),
      async *[Symbol.asyncIterator](): AsyncGenerator<Uint8Array> {
        await Promise.resolve();
        yield new TextEncoder().encode(`data: {"type":"response.completed","metadata":"${privateMarker}${'x'.repeat(513 * 1_024)}"}\n\n`);
      }
    });

    await worker.runOne();

    expect(jobs.terminal).toHaveBeenCalledWith(
      '00000000-0000-4000-8000-000000000001',
      'failed',
      { code: 'sse_frame_too_large', retryable: true }
    );
    expect(JSON.stringify(logs)).not.toContain(privateMarker);
  });

  it('maps known Undici/socket failures to one safe transport category', async () => {
    const transportError = Object.assign(new Error('raw fetch details'), {
      cause: Object.assign(new Error('raw socket details'), { code: 'UND_ERR_SOCKET' })
    });
    const { jobs, logs, worker } = createWorker(undefined, transportError);

    await worker.runOne();

    expect(jobs.terminal).toHaveBeenCalledWith(
      '00000000-0000-4000-8000-000000000001',
      'failed',
      { code: 'upstream_transport_error', retryable: true }
    );
    expect(JSON.stringify(logs)).not.toContain('raw socket details');
  });

  it('maps an untyped persistence or other failure to internal without retaining native text', async () => {
    const { jobs, logs, worker } = createWorker(undefined, undefined, new Error('raw persistence failure details'));

    await worker.runOne();

    expect(jobs.terminal).toHaveBeenCalledWith(
      '00000000-0000-4000-8000-000000000001',
      'failed',
      { code: 'internal', retryable: true }
    );
    expect(JSON.stringify(logs)).not.toContain('raw persistence failure details');
  });
});

function createWorker(
  body?: WorkerBody,
  openError?: Error,
  appendError?: Error,
  queuedToClaimedMs = 0
): { jobs: { terminal: ReturnType<typeof vi.fn> }; logs: SafeDiagnostic[]; payloads: unknown[]; worker: RelayWorker } {
  let sequence = 0;
  const jobs = {
    claim: vi.fn().mockResolvedValue({
      id: '00000000-0000-4000-8000-000000000001',
      profileKind: 'terra',
      profileRevision: 1,
      queuedToClaimedMs,
      snapshot: {
        input: 'safe input', history: [], uploadIds: [],
        profile: { kind: 'terra', baseUrl: 'https://provider.example/v1', modelId: 'model', displayName: 'Test', effort: 'medium', revision: 1, keyConfigured: true, apiKey: 'test-only' }
      }
    }),
    cancellationRequested: vi.fn().mockResolvedValue(false),
    append: vi.fn().mockImplementation((_jobId: string, event: RelayEventWithoutSequence): Promise<RelayEvent> => {
      if (appendError !== undefined) return Promise.reject(appendError);
      return Promise.resolve({ ...event, seq: ++sequence } as RelayEvent);
    }),
    markUpstreamStarted: vi.fn().mockResolvedValue(true),
    heartbeat: vi.fn().mockResolvedValue(true),
    releaseLease: vi.fn().mockResolvedValue(undefined),
    terminal: vi.fn().mockImplementation((_jobId: string, _status: string, error: { code: string; retryable: boolean }) => (
      Promise.resolve({ type: 'terminal', status: 'failed', ...error, seq: ++sequence } as RelayEvent)
    )),
    ownsLease: vi.fn().mockResolvedValue(true)
  };
  const payloads: unknown[] = [];
  const egress = {
    openResponses: vi.fn().mockImplementation((_baseUrl: string, _apiKey: string, payload: unknown) => {
      payloads.push(payload);
      if (openError !== undefined) return Promise.reject(openError);
      return Promise.resolve({
        response: { status: 200, body: body ?? chunks() },
        close: (): Promise<void> => Promise.resolve()
      });
    })
  } as unknown as UpstreamEgress;
  const logs: SafeDiagnostic[] = [];
  const worker = new RelayWorker(
    jobs as unknown as JobService,
    { readForJob: vi.fn().mockResolvedValue([]) } as unknown as EncryptedUploadStore,
    egress,
    { leaseMs: 9_000, jobMaxMs: 30 * 60 * 1_000 } as RelayConfig,
    { emit: (event) => logs.push(event) }
  );
  return { jobs, logs, payloads, worker };
}

type WorkerBody = AsyncIterable<Uint8Array> & { cancel?: () => Promise<void> };

async function* chunks(...values: string[]): AsyncGenerator<Uint8Array> {
  for (const value of values) {
    await Promise.resolve();
    yield new TextEncoder().encode(value);
  }
}

async function settle(): Promise<void> {
  for (let index = 0; index < 10; index += 1) await Promise.resolve();
}

function delay(milliseconds: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}
