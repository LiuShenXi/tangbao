import { z } from 'zod';

const noControl = (value: string): boolean => [...value].every((character) => {
  const code = character.charCodeAt(0);
  return code > 31 && code !== 127;
});
const boundedText = (maximum: number) => z.string().trim().min(1).max(maximum).refine(noControl, 'control characters are not allowed');
// Stream chunks are concatenated by the client. Whitespace is content, so
// unlike metadata fields a delta must never be trimmed or otherwise repaired.
const boundedDelta = (maximumBytes: number) => z.string().min(1)
  .refine((value) => Buffer.byteLength(value, 'utf8') <= maximumBytes, 'delta is too large')
  .refine((value) => [...value].every((character) => {
    const code = character.charCodeAt(0);
    return code === 9 || code === 10 || code === 13 || (code >= 32 && code !== 127);
  }), 'unsafe control character');
const boundedMessage = (maximumBytes: number) => z.string()
  .refine((value) => value.trim().length > 0, 'message must contain non-whitespace text')
  .refine((value) => Buffer.byteLength(value, 'utf8') <= maximumBytes, 'message is too large')
  .refine((value) => [...value].every((character) => {
    const code = character.charCodeAt(0);
    return code === 9 || code === 10 || code === 13 || (code >= 32 && code !== 127);
  }), 'unsafe control character');

export const modelKindSchema = z.enum(['terra', 'sol', 'grok']);
export type ModelKind = z.infer<typeof modelKindSchema>;
export const effortSchema = z.enum(['medium', 'high', 'xhigh']);
export type ReasoningEffort = z.infer<typeof effortSchema>;
export const terminalStatusSchema = z.enum(['completed', 'failed', 'cancelled']);
export type TerminalStatus = z.infer<typeof terminalStatusSchema>;
export const jobStateSchema = z.enum(['queued', 'running', 'completed', 'failed', 'cancelled']);
export type JobState = z.infer<typeof jobStateSchema>;

export const safeErrorSchema = z.object({
  code: z.enum([
    'authentication_required', 'profile_not_configured', 'profile_invalid', 'upstream_authentication',
    'upstream_rate_limited', 'upstream_timeout', 'upstream_unavailable', 'upstream_protocol_error',
    'sse_truncated', 'sse_frame_too_large', 'upstream_transport_error',
    'job_timeout', 'cancelled', 'relay_restarted', 'delivery_expired', 'internal'
  ]),
  retryable: z.boolean()
}).strict();
export type SafeRelayError = z.infer<typeof safeErrorSchema>;

const sourceSchema = z.object({
  title: boundedText(200),
  url: z.string().url().max(2048).refine((value) => value.startsWith('https://'), 'source must use HTTPS')
}).strict();

export const relayEventWithoutSequenceSchema = z.discriminatedUnion('type', [
  z.object({ type: z.literal('phase'), phase: z.enum(['preparing', 'reasoning', 'searching', 'generating']) }).strict(),
  z.object({ type: z.literal('reasoning_summary_delta'), delta: boundedDelta(2_000) }).strict(),
  z.object({ type: z.literal('text_delta'), delta: boundedDelta(8_000) }).strict(),
  z.object({ type: z.literal('tool_activity'), kind: z.literal('webSearch'), status: z.enum(['started', 'completed', 'failed']), displayText: boundedText(240) }).strict(),
  z.object({ type: z.literal('sources'), sources: z.array(sourceSchema).min(1).max(8) }).strict(),
  z.object({
    type: z.literal('terminal'), status: terminalStatusSchema,
    inputTokens: z.number().int().nonnegative().max(10_000_000).optional(),
    outputTokens: z.number().int().nonnegative().max(10_000_000).optional(),
    totalTokens: z.number().int().nonnegative().max(20_000_000).optional(),
    code: safeErrorSchema.shape.code.optional(), retryable: z.boolean().optional()
  }).strict()
]);
export type RelayEventWithoutSequence = z.infer<typeof relayEventWithoutSequenceSchema>;
const sequenceSchema = { seq: z.number().int().positive().max(2_147_483_647) };
export const relayEventSchema = z.discriminatedUnion('type', [
  z.object({ ...sequenceSchema, type: z.literal('phase'), phase: z.enum(['preparing', 'reasoning', 'searching', 'generating']) }).strict(),
  z.object({ ...sequenceSchema, type: z.literal('reasoning_summary_delta'), delta: boundedDelta(2_000) }).strict(),
  z.object({ ...sequenceSchema, type: z.literal('text_delta'), delta: boundedDelta(8_000) }).strict(),
  z.object({ ...sequenceSchema, type: z.literal('tool_activity'), kind: z.literal('webSearch'), status: z.enum(['started', 'completed', 'failed']), displayText: boundedText(240) }).strict(),
  z.object({ ...sequenceSchema, type: z.literal('sources'), sources: z.array(sourceSchema).min(1).max(8) }).strict(),
  z.object({
    ...sequenceSchema, type: z.literal('terminal'), status: terminalStatusSchema,
    inputTokens: z.number().int().nonnegative().max(10_000_000).optional(),
    outputTokens: z.number().int().nonnegative().max(10_000_000).optional(),
    totalTokens: z.number().int().nonnegative().max(20_000_000).optional(),
    code: safeErrorSchema.shape.code.optional(), retryable: z.boolean().optional()
  }).strict()
]);
export type RelayEvent = z.infer<typeof relayEventSchema>;

export const profileInputSchema = z.object({
  baseUrl: z.string().trim().min(1).max(2048),
  modelId: boundedText(128).refine((value) => !/\s/.test(value), 'model id must not contain whitespace'),
  displayName: boundedText(64),
  effort: effortSchema,
  apiKey: z.string().min(1).max(8_192).refine(noControl, 'control characters are not allowed').optional()
}).strict();
export type ProfileInput = z.infer<typeof profileInputSchema>;

export const profileProjectionSchema = z.object({
  kind: modelKindSchema,
  baseUrl: z.string().url().max(2048),
  modelId: z.string().max(128),
  displayName: z.string().max(64),
  effort: effortSchema,
  revision: z.number().int().positive(),
  keyConfigured: z.literal(true)
}).strict();
export type ProfileProjection = z.infer<typeof profileProjectionSchema>;

const historyItemSchema = z.object({
  role: z.enum(['user', 'assistant']),
  text: boundedMessage(12_000)
}).strict();
export type HistoryItem = z.infer<typeof historyItemSchema>;

const clientTurnIdSchema = z.string().min(1).max(128).regex(/^[A-Za-z0-9][A-Za-z0-9_-]*$/);

export const createJobInputSchema = z.object({
  clientTurnId: clientTurnIdSchema,
  // Older local clients supplied their conversation id here. The server
  // deliberately ignores it and binds the job to the authenticated session.
  sessionId: z.string().min(1).max(128).optional(),
  profileKind: modelKindSchema,
  history: z.array(historyItemSchema).max(24),
  input: boundedMessage(16_000),
  uploadIds: z.array(z.string().uuid()).max(4).default([])
}).strict();
export type CreateJobInput = z.infer<typeof createJobInputSchema>;

export const uploadResponseSchema = z.object({
  uploadId: z.string().uuid(),
  expiresAt: z.number().int().positive()
}).strict();

export const jobDescriptorSchema = z.object({
  id: z.string().uuid(),
  state: jobStateSchema,
  lastSequence: z.number().int().nonnegative(),
  profileRevision: z.number().int().positive(),
  terminalStatus: terminalStatusSchema.optional()
}).strict();
export type JobDescriptor = z.infer<typeof jobDescriptorSchema>;

export const registerInputSchema = z.object({
  email: z.string().trim().email().max(254),
  password: z.string().min(12).max(256)
}).strict();
export const loginInputSchema = registerInputSchema;
export const refreshInputSchema = z.object({ refreshToken: z.string().min(32).max(512) }).strict();
export const ackInputSchema = z.object({ lastSequence: z.number().int().positive() }).strict();

export type SessionResponse = {
  accessToken: string;
  refreshToken: string;
  accessTokenExpiresAt: number;
  sessionId: string;
};

export function parseBody<T>(schema: z.ZodType<T>, value: unknown): T | undefined {
  const parsed = schema.safeParse(value);
  return parsed.success ? parsed.data : undefined;
}

export function isTerminalState(state: JobState): state is TerminalStatus {
  return state === 'completed' || state === 'failed' || state === 'cancelled';
}
