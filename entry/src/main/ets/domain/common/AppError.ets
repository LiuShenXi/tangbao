/**
 * A safe, provider-independent error contract. Raw provider responses and
 * credentials must never be placed in this type.
 */
export type AppErrorKind =
  | 'networkUnavailable'
  | 'timeout'
  | 'authentication'
  | 'rateLimited'
  | 'invalidRequest'
  | 'searchUnsupported'
  | 'interrupted'
  | 'storageFailure'
  | 'cancelled'
  | 'unknown';

export interface AppError {
  kind: AppErrorKind;
  /** A short, user-safe explanation selected by the application. */
  message: string;
  /** Whether retrying the same request is a valid recovery action. */
  retryable: boolean;
  /** An optional non-sensitive provider/status code for diagnostics. */
  code?: string;
}

export function appError(kind: AppErrorKind, message: string, retryable: boolean, code?: string): AppError {
  return {
    kind: kind,
    message: message,
    retryable: retryable,
    code: code
  };
}
