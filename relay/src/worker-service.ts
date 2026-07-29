import { randomUUID } from 'node:crypto';
import type { RelayConfig } from './config.js';
import type { RelayEvent, RelayEventWithoutSequence, SafeRelayError, TerminalStatus } from './contracts.js';
import type { UpstreamEgress } from './egress.js';
import type { JobService, JobSnapshot } from './jobs.js';
import type { NormalizedEventType, SafeLogger } from './logging.js';
import { providerError, ProviderEventDecoder, SseFrameTooLargeError, SseTruncatedError, sseDataFrames } from './provider.js';
import type { EncryptedUploadStore } from './uploads.js';

/**
 * Kept outside user content and sent on every active relay request. The client
 * renders only the corresponding terminal Markdown image syntax after its
 * strict direct-resource projection; ordinary page and social URLs remain
 * links rather than being treated as image payloads.
 */
export const RELAY_ASSISTANT_INSTRUCTIONS =
  '请默认使用简体中文，语气亲切自然。先直接回答，再补充必要说明；不确定时明确说明。使用联网信息时附上来源。' +
  '如需在回答中展示图片，只能使用标准 Markdown 图片语法 ![简短说明](https://直接图片资源)。该 URL 必须是可直接加载 image/* 的 HTTPS 图片资源。' +
  '不得把新闻、网页、社交帖子、搜索结果页或登录页作为图片 URL；这些内容必须使用普通 Markdown 链接。';

export class RelayWorker {
  private readonly workerId = `worker-${randomUUID()}`;

  public constructor(
    private readonly jobs: JobService,
    private readonly uploads: EncryptedUploadStore,
    private readonly egress: UpstreamEgress,
    private readonly config: RelayConfig,
    private readonly logger: SafeLogger
  ) {}

  public async runOne(): Promise<boolean> {
    const job = await this.jobs.claim(this.workerId);
    if (job === undefined) return false;
    const claimedAt = Date.now();
    this.logger.emit({ event: 'job_claimed', modelKind: job.profileKind });
    const controller = new AbortController();
    // Queue age is measured by PostgreSQL in JobService. The remaining
    // durations are measured by this worker after it receives the claim.
    const queuedToClaimedMs = safeQueueDuration(job.queuedToClaimedMs);
    const telemetry: WorkerTelemetry = {
      eventCount: 0,
      ...(queuedToClaimedMs === undefined ? {} : { queuedToClaimedMs })
    };
    let timeoutExpired = false;
    let streamTerminal = false;
    let monitorBusy = false;
    let monitorFailureLogged = false;
    let stopReason: 'cancelled' | 'lease_lost' | undefined;
    const monitor = setInterval(() => {
      if (monitorBusy) return;
      monitorBusy = true;
      void this.monitor(job.id)
        .then((result) => {
          if (result === 'continue') return;
          stopReason = result;
          controller.abort();
        })
        .catch(() => {
          // A transient database failure must not turn a healthy upstream
          // stream into a client-visible network failure. A later successful
          // heartbeat will still stop this worker if the lease was recovered.
          if (!monitorFailureLogged) {
            monitorFailureLogged = true;
            this.logger.emit({ event: 'job_monitor_failed', modelKind: job.profileKind, code: 'lease_monitor_failed' });
          }
        })
        .finally(() => { monitorBusy = false; });
    }, Math.max(1_000, Math.floor(this.config.leaseMs / 3)));
    const timeout = setTimeout(() => {
      timeoutExpired = true;
      controller.abort();
    }, this.config.jobMaxMs);
    try {
      if (await this.jobs.cancellationRequested(job.id)) {
        setCancelled(telemetry);
        return true;
      }
      observeEvent(telemetry, await this.jobs.append(job.id, { type: 'phase', phase: 'preparing' }));
      if (!(await this.jobs.markUpstreamStarted(job.id, this.workerId))) {
        stopReason = 'lease_lost';
        return true;
      }
      const files = await this.uploads.readForJob(job.id);
      let upstream: Awaited<ReturnType<UpstreamEgress['openResponses']>> | undefined;
      try {
        const payload = buildResponsesPayload(job.snapshot, files);
        upstream = await this.egress.openResponses(job.snapshot.profile.baseUrl, job.snapshot.profile.apiKey, payload, job.id, controller.signal);
        const upstreamHeadersElapsed = elapsedSince(claimedAt);
        if (upstreamHeadersElapsed !== undefined) telemetry.claimedToUpstreamHeadersMs ??= upstreamHeadersElapsed;
        if (upstream.response.status < 200 || upstream.response.status >= 300) {
          observeEvent(telemetry, await this.jobs.terminal(job.id, 'failed', mapStatus(upstream.response.status)));
          return true;
        }
        if (upstream.response.body === null) {
          observeEvent(telemetry, await this.jobs.terminal(job.id, 'failed', providerError('upstream_protocol_error', true)));
          return true;
        }
        const decoder = new ProviderEventDecoder();
        for await (const frame of sseDataFrames(upstream.response.body)) {
          if (await this.jobs.cancellationRequested(job.id)) {
            setCancelled(telemetry);
            controller.abort();
            return true;
          }
          const events = decoder.decode(frame);
          observeUpstreamEvents(telemetry, claimedAt, events);
          for (const event of events) {
            const appended = observeEvent(telemetry, await this.jobs.append(job.id, event));
            if (appended?.type === 'terminal') {
              streamTerminal = true;
              break;
            }
          }
          if (streamTerminal) break;
        }
        if (!streamTerminal) {
          const events = decoder.finish();
          observeUpstreamEvents(telemetry, claimedAt, events);
          for (const event of events) {
            const appended = observeEvent(telemetry, await this.jobs.append(job.id, event));
            if (appended?.type === 'terminal') {
              streamTerminal = true;
              break;
            }
          }
        }
        if (!streamTerminal) {
          observeEvent(telemetry, await this.jobs.terminal(job.id, 'failed', timeoutExpired
            ? providerError('job_timeout', true)
            : providerError('upstream_protocol_error', true)));
        }
      } finally {
        for (const file of files) file.content.fill(0);
        await upstream?.response.body?.cancel().catch(() => undefined);
        await upstream?.close();
      }
    } catch (error: unknown) {
      if (timeoutExpired) {
        observeEvent(telemetry, await this.jobs.terminal(job.id, 'failed', providerError('job_timeout', true)));
      } else if (!(await this.jobs.ownsLease(job.id, this.workerId))) {
        stopReason = 'lease_lost';
        // Recovery removed this lease after a crash/partition signal. Do not
        // overwrite potentially successful upstream work with a duplicate or
        // a premature terminal error.
      } else if (!(await this.jobs.cancellationRequested(job.id))) {
        observeEvent(telemetry, await this.jobs.terminal(job.id, 'failed', classifyWorkerFailure(error)));
      } else {
        setCancelled(telemetry);
      }
    } finally {
      clearTimeout(timeout);
      clearInterval(monitor);
      await this.jobs.releaseLease(job.id, this.workerId);
      this.logOutcome(job.profileKind, claimedAt, telemetry, stopReason);
    }
    return true;
  }

  public async recoverAndReap(): Promise<void> {
    await this.jobs.recoverExpiredLeases();
    const reaped = await this.jobs.reap();
    const cleanup = await this.jobs.claimUploadCleanup(this.workerId);
    for (const entry of cleanup) {
      try {
        await this.uploads.deleteEncryptedPath(entry);
        await this.jobs.completeUploadCleanup(entry.id, this.workerId);
      } catch {
        await this.jobs.retryUploadCleanup(entry.id, this.workerId);
      }
    }
    if (reaped > 0 || cleanup.length > 0) {
      this.logger.emit({ event: 'job_reaped', byteCount: reaped + cleanup.length });
    }
  }

  private async monitor(jobId: string): Promise<'continue' | 'cancelled' | 'lease_lost'> {
    const [lease, cancellation] = await Promise.allSettled([
      this.jobs.heartbeat(jobId, this.workerId),
      this.jobs.cancellationRequested(jobId)
    ]);
    if (cancellation.status === 'fulfilled' && cancellation.value) return 'cancelled';
    if (lease.status !== 'fulfilled' || cancellation.status !== 'fulfilled') throw new Error('lease_monitor_failed');
    return lease.value ? 'continue' : 'lease_lost';
  }

  private logOutcome(modelKind: 'terra' | 'sol' | 'grok', claimedAt: number, telemetry: WorkerTelemetry, stopReason: 'cancelled' | 'lease_lost' | undefined): void {
    const durationMs = elapsedSince(claimedAt);
    const common = {
      modelKind,
      ...(durationMs === undefined ? {} : { durationMs }),
      eventCount: telemetry.eventCount,
      ...(telemetry.lastEventType === undefined ? {} : { eventType: telemetry.lastEventType })
    };
    if (telemetry.terminalStatus !== undefined) {
      this.logger.emit({
        event: 'job_terminal',
        ...common,
        ...(telemetry.queuedToClaimedMs === undefined ? {} : { queuedToClaimedMs: telemetry.queuedToClaimedMs }),
        ...(telemetry.claimedToUpstreamHeadersMs === undefined ? {} : { claimedToUpstreamHeadersMs: telemetry.claimedToUpstreamHeadersMs }),
        ...(telemetry.claimedToFirstNormalizedEventMs === undefined ? {} : { claimedToFirstNormalizedEventMs: telemetry.claimedToFirstNormalizedEventMs }),
        ...(telemetry.claimedToFirstReasoningMs === undefined ? {} : { claimedToFirstReasoningMs: telemetry.claimedToFirstReasoningMs }),
        ...(telemetry.claimedToFirstSearchMs === undefined ? {} : { claimedToFirstSearchMs: telemetry.claimedToFirstSearchMs }),
        ...(telemetry.claimedToFirstSearchCompletedMs === undefined ? {} : { claimedToFirstSearchCompletedMs: telemetry.claimedToFirstSearchCompletedMs }),
        ...(telemetry.claimedToFirstTextMs === undefined ? {} : { claimedToFirstTextMs: telemetry.claimedToFirstTextMs }),
        terminalStatus: telemetry.terminalStatus,
        ...(telemetry.terminalCode === undefined ? {} : { code: telemetry.terminalCode })
      });
      return;
    }
    this.logger.emit({ event: 'job_execution_stopped', ...common, code: stopReason ?? 'worker_stopped' });
  }
}

const TRANSPORT_ERROR_CODES = new Set([
  'UND_ERR_SOCKET',
  'UND_ERR_CONNECT_TIMEOUT',
  'UND_ERR_HEADERS_TIMEOUT',
  'UND_ERR_BODY_TIMEOUT',
  'ECONNRESET',
  'ETIMEDOUT'
]);

function classifyWorkerFailure(error: unknown): SafeRelayError {
  if (error instanceof SseTruncatedError) return providerError('sse_truncated', true);
  if (error instanceof SseFrameTooLargeError) return providerError('sse_frame_too_large', true);
  if (hasKnownTransportCode(error)) return providerError('upstream_transport_error', true);
  // Job persistence and all other unexpected failures do not expose a typed
  // native discriminator at this boundary, so keep them distinct from a
  // known upstream outage without deriving a code from error text/details.
  return providerError('internal', true);
}

function hasKnownTransportCode(error: unknown): boolean {
  return [error, errorCause(error)].some((value) => (
    typeof value === 'object'
    && value !== null
    && 'code' in value
    && typeof value.code === 'string'
    && TRANSPORT_ERROR_CODES.has(value.code)
  ));
}

function errorCause(error: unknown): unknown {
  if (typeof error !== 'object' || error === null || !('cause' in error)) return undefined;
  return error.cause;
}

type WorkerTelemetry = {
  eventCount: number;
  queuedToClaimedMs?: number;
  claimedToUpstreamHeadersMs?: number;
  claimedToFirstNormalizedEventMs?: number;
  claimedToFirstReasoningMs?: number;
  claimedToFirstSearchMs?: number;
  claimedToFirstSearchCompletedMs?: number;
  claimedToFirstTextMs?: number;
  lastEventType?: NormalizedEventType;
  terminalStatus?: TerminalStatus;
  terminalCode?: string;
};

function observeUpstreamEvents(telemetry: WorkerTelemetry, claimedAt: number, events: readonly RelayEventWithoutSequence[]): void {
  const elapsed = elapsedSince(claimedAt);
  if (elapsed === undefined || events.length === 0) return;
  telemetry.claimedToFirstNormalizedEventMs ??= elapsed;
  for (const event of events) {
    if (event.type === 'phase' && event.phase === 'reasoning') telemetry.claimedToFirstReasoningMs ??= elapsed;
    if ((event.type === 'phase' && event.phase === 'searching')
      || (event.type === 'tool_activity' && event.kind === 'webSearch')) {
      telemetry.claimedToFirstSearchMs ??= elapsed;
    }
    if (event.type === 'tool_activity' && event.kind === 'webSearch' && event.status === 'completed') {
      telemetry.claimedToFirstSearchCompletedMs ??= elapsed;
    }
    if (event.type === 'text_delta') telemetry.claimedToFirstTextMs ??= elapsed;
  }
}

function elapsedSince(startedAt: number, now = Date.now()): number | undefined {
  return safeDuration(now - startedAt);
}

function safeDuration(value: number): number | undefined {
  return Number.isInteger(value) && value >= 0 && value <= 24 * 60 * 60 * 1_000 ? value : undefined;
}

function safeQueueDuration(value: number): number | undefined {
  return Number.isInteger(value) && value >= 0 && value <= 7 * 24 * 60 * 60 * 1_000 ? value : undefined;
}

function observeEvent(telemetry: WorkerTelemetry, event: RelayEvent | undefined): RelayEvent | undefined {
  if (event === undefined) return undefined;
  telemetry.eventCount += 1;
  telemetry.lastEventType = event.type;
  if (event.type === 'terminal') {
    telemetry.terminalStatus = event.status;
    if (event.code === undefined) delete telemetry.terminalCode;
    else telemetry.terminalCode = event.code;
  }
  return event;
}

function setCancelled(telemetry: WorkerTelemetry): void {
  if (telemetry.terminalStatus !== undefined) return;
  telemetry.terminalStatus = 'cancelled';
  telemetry.terminalCode = 'cancelled';
}

function buildResponsesPayload(snapshot: JobSnapshot, uploads: Awaited<ReturnType<EncryptedUploadStore['readForJob']>>): unknown {
  let imageParts: Array<{ type: 'input_image'; image_url: string; detail: 'auto' }> = [];
  try {
    imageParts = uploads.map((upload) => ({
      type: 'input_image',
      image_url: `data:${upload.mimeType};base64,${upload.content.toString('base64')}`,
      detail: 'auto' as const
    }));
    return {
      model: snapshot.profile.modelId,
      instructions: RELAY_ASSISTANT_INSTRUCTIONS,
      input: [
        ...snapshot.history.map((item) => ({
          role: item.role,
          content: [{ type: item.role === 'user' ? 'input_text' : 'output_text', text: item.text }]
        })),
        { role: 'user', content: [{ type: 'input_text', text: snapshot.input }, ...imageParts] }
      ],
      reasoning: { effort: snapshot.profile.effort },
      store: false,
      stream: true,
      tools: [{ type: 'web_search' }],
      tool_choice: 'auto',
      include: ['web_search_call.action.sources']
    };
  } finally {
    // The request serializer consumes imageParts immediately; do not retain its
    // contents in a shared cache or persistence layer.
    imageParts = [];
  }
}

function mapStatus(status: number) {
  if (status === 401 || status === 403) return providerError('upstream_authentication', false);
  if (status === 429) return providerError('upstream_rate_limited', true);
  if (status === 408 || status === 504) return providerError('upstream_timeout', true);
  return providerError('upstream_unavailable', status >= 500);
}
