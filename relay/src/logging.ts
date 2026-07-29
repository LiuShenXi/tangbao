import type { ModelKind, TerminalStatus } from './contracts.js';

export type SafeDiagnostic = {
  event: 'request_rejected' | 'session_revoked' | 'job_claimed' | 'job_terminal' | 'job_execution_stopped' | 'job_monitor_failed' | 'job_reaped' | 'upstream_status';
  modelKind?: ModelKind;
  status?: number;
  code?: string;
  durationMs?: number;
  queuedToClaimedMs?: number;
  claimedToUpstreamHeadersMs?: number;
  claimedToFirstNormalizedEventMs?: number;
  claimedToFirstReasoningMs?: number;
  claimedToFirstSearchMs?: number;
  claimedToFirstSearchCompletedMs?: number;
  claimedToFirstTextMs?: number;
  byteCount?: number;
  eventCount?: number;
  eventType?: NormalizedEventType;
  terminalStatus?: TerminalStatus;
};

const TOKEN = /^[a-z0-9_]{1,64}$/;
const EVENTS = new Set<SafeDiagnostic['event']>([
  'request_rejected', 'session_revoked', 'job_claimed', 'job_terminal',
  'job_execution_stopped', 'job_monitor_failed', 'job_reaped', 'upstream_status'
]);
const MODEL_KINDS = new Set<ModelKind>(['terra', 'sol', 'grok']);
const TERMINAL_STATUSES = new Set<TerminalStatus>(['completed', 'failed', 'cancelled']);
const EVENT_TYPES = new Set<NormalizedEventType>([
  'phase', 'reasoning_summary_delta', 'text_delta', 'tool_activity', 'sources', 'terminal'
]);
const MAX_WORKER_DURATION_MS = 24 * 60 * 60 * 1_000;
// Jobs may remain queued until the configured retention deadline (at most
// seven days); this PostgreSQL-derived queue age is not a worker duration.
const MAX_QUEUE_DURATION_MS = 7 * 24 * 60 * 60 * 1_000;
const MAX_COUNT = 10_000_000;

export type NormalizedEventType = 'phase' | 'reasoning_summary_delta' | 'text_delta' | 'tool_activity' | 'sources' | 'terminal';

export interface SafeLogger {
  emit(event: SafeDiagnostic): void;
}

export class JsonSafeLogger implements SafeLogger {
  public emit(event: SafeDiagnostic): void {
    const safe = safeDiagnostic(event);
    if (safe !== undefined) process.stdout.write(`${JSON.stringify(safe)}\n`);
  }
}

export const silentLogger: SafeLogger = { emit: () => undefined };

function safeDiagnostic(event: SafeDiagnostic): SafeDiagnostic | undefined {
  if (!EVENTS.has(event.event) || (event.code !== undefined && !TOKEN.test(event.code))) return undefined;
  if (event.event !== 'job_terminal' && hasFirstTokenLatency(event)) return undefined;
  if (event.modelKind !== undefined && !MODEL_KINDS.has(event.modelKind)) return undefined;
  if (event.terminalStatus !== undefined && !TERMINAL_STATUSES.has(event.terminalStatus)) return undefined;
  if (event.eventType !== undefined && !EVENT_TYPES.has(event.eventType)) return undefined;
  if (!safeInteger(event.status, 100, 599) || !safeInteger(event.durationMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.queuedToClaimedMs, 0, MAX_QUEUE_DURATION_MS)
    || !safeInteger(event.claimedToUpstreamHeadersMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.claimedToFirstNormalizedEventMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.claimedToFirstReasoningMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.claimedToFirstSearchMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.claimedToFirstSearchCompletedMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.claimedToFirstTextMs, 0, MAX_WORKER_DURATION_MS)
    || !safeInteger(event.byteCount, 0, MAX_COUNT) || !safeInteger(event.eventCount, 0, MAX_COUNT)) return undefined;
  return {
    event: event.event,
    ...(event.modelKind === undefined ? {} : { modelKind: event.modelKind }),
    ...(event.status === undefined ? {} : { status: event.status }),
    ...(event.code === undefined ? {} : { code: event.code }),
    ...(event.durationMs === undefined ? {} : { durationMs: event.durationMs }),
    ...(event.queuedToClaimedMs === undefined ? {} : { queuedToClaimedMs: event.queuedToClaimedMs }),
    ...(event.claimedToUpstreamHeadersMs === undefined ? {} : { claimedToUpstreamHeadersMs: event.claimedToUpstreamHeadersMs }),
    ...(event.claimedToFirstNormalizedEventMs === undefined ? {} : { claimedToFirstNormalizedEventMs: event.claimedToFirstNormalizedEventMs }),
    ...(event.claimedToFirstReasoningMs === undefined ? {} : { claimedToFirstReasoningMs: event.claimedToFirstReasoningMs }),
    ...(event.claimedToFirstSearchMs === undefined ? {} : { claimedToFirstSearchMs: event.claimedToFirstSearchMs }),
    ...(event.claimedToFirstSearchCompletedMs === undefined ? {} : { claimedToFirstSearchCompletedMs: event.claimedToFirstSearchCompletedMs }),
    ...(event.claimedToFirstTextMs === undefined ? {} : { claimedToFirstTextMs: event.claimedToFirstTextMs }),
    ...(event.byteCount === undefined ? {} : { byteCount: event.byteCount }),
    ...(event.eventCount === undefined ? {} : { eventCount: event.eventCount }),
    ...(event.eventType === undefined ? {} : { eventType: event.eventType }),
    ...(event.terminalStatus === undefined ? {} : { terminalStatus: event.terminalStatus })
  };
}

function hasFirstTokenLatency(event: SafeDiagnostic): boolean {
  return event.queuedToClaimedMs !== undefined
    || event.claimedToUpstreamHeadersMs !== undefined
    || event.claimedToFirstNormalizedEventMs !== undefined
    || event.claimedToFirstReasoningMs !== undefined
    || event.claimedToFirstSearchMs !== undefined
    || event.claimedToFirstSearchCompletedMs !== undefined
    || event.claimedToFirstTextMs !== undefined;
}

function safeInteger(value: number | undefined, minimum: number, maximum: number): boolean {
  return value === undefined || (Number.isInteger(value) && value >= minimum && value <= maximum);
}
