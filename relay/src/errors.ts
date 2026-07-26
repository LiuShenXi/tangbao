export type ErrorCode =
  | 'bad_request' | 'authentication_required' | 'invalid_credentials' | 'account_unavailable'
  | 'not_found' | 'conflict' | 'profile_invalid' | 'profile_not_configured'
  | 'forbidden' | 'delivery_not_terminal' | 'delivery_cursor_invalid' | 'payload_too_large'
  | 'unsupported_media_type' | 'rate_limited' | 'internal';

export class RelayHttpError extends Error {
  public constructor(public readonly statusCode: number, public readonly code: ErrorCode) {
    super(code);
  }
}

export function safeErrorCode(error: unknown): ErrorCode {
  return error instanceof RelayHttpError ? error.code : 'internal';
}
