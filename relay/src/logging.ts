import type { ModelKind } from './contracts.js';

export type SafeDiagnostic = {
  event: 'request_rejected' | 'session_revoked' | 'job_claimed' | 'job_terminal' | 'job_reaped' | 'upstream_status';
  modelKind?: ModelKind;
  status?: number;
  code?: string;
  durationMs?: number;
  byteCount?: number;
  eventType?: 'phase' | 'reasoning_summary_delta' | 'text_delta' | 'tool_activity' | 'sources' | 'terminal';
};

const TOKEN = /^[a-z0-9_]{1,64}$/;

export interface SafeLogger {
  emit(event: SafeDiagnostic): void;
}

export class JsonSafeLogger implements SafeLogger {
  public emit(event: SafeDiagnostic): void {
    if (!TOKEN.test(event.event) || (event.code !== undefined && !TOKEN.test(event.code))) {
      return;
    }
    process.stdout.write(`${JSON.stringify(event)}\n`);
  }
}

export const silentLogger: SafeLogger = { emit: () => undefined };
