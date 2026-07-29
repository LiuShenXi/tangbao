import { AppError } from '../common/AppError';
import { Attachment, ChatMessage, ChatSession, SearchSource, TokenUsage, ToolActivity } from '../chat/ChatEntities';
import { ModelKind, ReasoningEffort } from '../model/ModelProfile';

/**
 * The mobile-visible relay protocol. These shapes deliberately exclude raw
 * provider frames, API keys, bearer tokens, and hidden reasoning content.
 */
export type RelayJobState = 'queued' | 'running' | 'completed' | 'failed' | 'cancelled';
export type RelayTerminalStatus = 'completed' | 'failed' | 'cancelled';
export type RelayPhase = 'preparing' | 'reasoning' | 'searching' | 'generating';
export type RelayEventType = 'phase' | 'reasoning_summary_delta' | 'text_delta' | 'tool_activity' | 'sources' | 'terminal';

export interface RelayProfile {
  kind: ModelKind;
  baseUrl: string;
  modelId: string;
  displayName: string;
  effort: ReasoningEffort;
  revision: number;
  keyConfigured: boolean;
}

/** `apiKey` is request-only; no profile response or persistence type contains it. */
export interface RelayProfileUpsert {
  kind: ModelKind;
  baseUrl: string;
  modelId: string;
  displayName: string;
  effort: ReasoningEffort;
  apiKey?: string;
}

/** Safe result of validating a draft profile without storing it. */
export interface RelayProfileValidationResult {
  status: 'connected' | 'failed';
  category?: 'network' | 'auth' | 'timeout' | 'invalid' | 'unavailable';
}

export interface RelaySession {
  accessToken: string;
  accessTokenExpiresAt: number;
  sessionId: string;
}

/** A relay boundary may expose only this already-sanitized application error. */
export class RelayOperationFailure extends Error {
  readonly error: AppError;

  constructor(error: AppError) {
    super(error.message);
    this.error = error;
  }
}

export interface RelayAuthenticationState {
  signedIn: boolean;
  sessionId?: string;
  /** A persisted session exists but refresh is temporarily unavailable. */
  offline?: boolean;
}

export interface RelayJobDescriptor {
  id: string;
  state: RelayJobState;
  lastSequence: number;
  profileRevision: number;
  terminalStatus?: RelayTerminalStatus;
}

export interface RelayHistoryTurn {
  role: 'user' | 'assistant';
  text: string;
}

export interface RelayJobCreateInput {
  clientTurnId: string;
  profileKind: ModelKind;
  history: Array<RelayHistoryTurn>;
  input: string;
  uploadIds: Array<string>;
}

export interface RelayUpload {
  uploadId: string;
  expiresAt: number;
}

/**
 * A normalized event is the only relay data allowed past the network decoder.
 * `reasoningSummaryDelta` is explicitly provider-approved summary text, never
 * a substitute for hidden chain-of-thought.
 */
export interface RelayEvent {
  seq: number;
  type: RelayEventType;
  phase?: RelayPhase;
  reasoningSummaryDelta?: string;
  textDelta?: string;
  activity?: ToolActivity;
  sources?: Array<SearchSource>;
  terminalStatus?: RelayTerminalStatus;
  usage?: TokenUsage;
  error?: AppError;
}

export interface RelayEventObserver {
  /** Resolves only after the normalized event is durably applied locally. */
  onEvent(event: RelayEvent): Promise<void>;
  onConnectionState(state: 'connected' | 'recovering' | 'offline'): void;
}

/** Closing only ends this client subscription. It never cancels the relay job. */
export interface RelaySubscription {
  close(): void;
}

export interface RelayJobBinding {
  assistantMessageId: string;
  clientTurnId: string;
  relayJobId?: string;
  profileRevision: number;
  lastAppliedSequence: number;
  state: RelayJobState | 'submitting';
  /** Durable local intent: do not submit/replay this turn as active after Stop. */
  cancelRequested: boolean;
}

/**
 * Everything needed to retry a locally persisted submission that has not yet
 * received a relay job id. The repository owns reconstruction so recovery
 * cannot accidentally depend on stale page or process state.
 */
export interface RelaySubmissionCandidate {
  binding: RelayJobBinding;
  session: ChatSession;
  user: ChatMessage;
  assistant: ChatMessage;
  /** Already bounded to completed prior turns only. */
  history: Array<ChatMessage>;
  /** Current-turn attachments only; they are encoded/uploaded request-locally. */
  attachments: Array<Attachment>;
  /** Opaque relay uploads persisted before job creation for idempotent retry. */
  uploadIds: Array<string>;
  profileKind: ModelKind;
}

export interface RelayEventApplyResult {
  outcome: 'applied' | 'duplicate' | 'gap';
  binding: RelayJobBinding;
  terminal: boolean;
}
