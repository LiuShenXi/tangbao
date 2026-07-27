import { randomUUID } from 'node:crypto';
import type { RelayConfig } from './config.js';
import type { UpstreamEgress } from './egress.js';
import type { JobService, JobSnapshot } from './jobs.js';
import type { SafeLogger } from './logging.js';
import { providerError, ProviderEventDecoder, sseDataFrames } from './provider.js';
import type { EncryptedUploadStore } from './uploads.js';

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
    const started = Date.now();
    this.logger.emit({ event: 'job_claimed', modelKind: job.profileKind });
    const controller = new AbortController();
    let timeoutExpired = false;
    let streamTerminal = false;
    let monitorBusy = false;
    const monitor = setInterval(() => {
      if (monitorBusy) return;
      monitorBusy = true;
      void this.monitor(job.id, controller)
        .catch(() => controller.abort())
        .finally(() => { monitorBusy = false; });
    }, Math.max(1_000, Math.floor(this.config.leaseMs / 3)));
    const timeout = setTimeout(() => {
      timeoutExpired = true;
      controller.abort();
    }, this.config.jobMaxMs);
    try {
      if (await this.jobs.cancellationRequested(job.id)) return true;
      await this.jobs.append(job.id, { type: 'phase', phase: 'preparing' });
      if (!(await this.jobs.markUpstreamStarted(job.id, this.workerId))) return true;
      const files = await this.uploads.readForJob(job.id);
      let upstream: Awaited<ReturnType<UpstreamEgress['openResponses']>> | undefined;
      try {
        const payload = buildResponsesPayload(job.snapshot, files);
        upstream = await this.egress.openResponses(job.snapshot.profile.baseUrl, job.snapshot.profile.apiKey, payload, job.id, controller.signal);
        if (upstream.response.status < 200 || upstream.response.status >= 300) {
          await this.jobs.terminal(job.id, 'failed', mapStatus(upstream.response.status));
          return true;
        }
        if (upstream.response.body === null) {
          await this.jobs.terminal(job.id, 'failed', providerError('upstream_protocol_error', true));
          return true;
        }
        const decoder = new ProviderEventDecoder();
        for await (const frame of sseDataFrames(upstream.response.body)) {
          if (await this.jobs.cancellationRequested(job.id)) {
            controller.abort();
            return true;
          }
          for (const event of decoder.decode(frame)) {
            const appended = await this.jobs.append(job.id, event);
            if (appended?.type === 'terminal') {
              streamTerminal = true;
              break;
            }
          }
          if (streamTerminal) break;
        }
        if (!streamTerminal) {
          for (const event of decoder.finish()) {
            const appended = await this.jobs.append(job.id, event);
            if (appended?.type === 'terminal') {
              streamTerminal = true;
              break;
            }
          }
        }
        if (!streamTerminal) {
          await this.jobs.terminal(job.id, 'failed', timeoutExpired
            ? providerError('job_timeout', true)
            : providerError('upstream_protocol_error', true));
        }
      } finally {
        for (const file of files) file.content.fill(0);
        await upstream?.response.body?.cancel().catch(() => undefined);
        await upstream?.close();
      }
    } catch {
      if (timeoutExpired) {
        await this.jobs.terminal(job.id, 'failed', providerError('job_timeout', true));
      } else if (!(await this.jobs.ownsLease(job.id, this.workerId))) {
        // Recovery removed this lease after a crash/partition signal. Do not
        // overwrite potentially successful upstream work with a duplicate or
        // a premature terminal error.
      } else if (!(await this.jobs.cancellationRequested(job.id))) {
        await this.jobs.terminal(job.id, 'failed', providerError('upstream_unavailable', true));
      }
    } finally {
      clearTimeout(timeout);
      clearInterval(monitor);
      await this.jobs.releaseLease(job.id, this.workerId);
      this.logger.emit({ event: 'job_terminal', modelKind: job.profileKind, durationMs: Date.now() - started });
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

  private async monitor(jobId: string, controller: AbortController): Promise<void> {
    const [leased, cancelled] = await Promise.all([
      this.jobs.heartbeat(jobId, this.workerId),
      this.jobs.cancellationRequested(jobId)
    ]);
    if (!leased || cancelled) controller.abort();
  }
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
