import { AppError } from '../common/AppError';
import {
  Attachment,
  ChatMessage,
  ChatSession,
  ResponseStreamEvent,
  SearchSource,
  ToolActivity
} from '../chat/ChatEntities';
import { ModelKind, ModelProfile, ModelSelection, ReasoningEffort } from '../model/ModelProfile';
import {
  RelayAuthenticationState,
  RelayEvent,
  RelayEventApplyResult,
  RelayEventObserver,
  RelayHistoryTurn,
  RelayJobBinding,
  RelayJobCreateInput,
  RelayJobDescriptor,
  RelaySubmissionCandidate,
  RelayProfile,
  RelayProfileValidationResult,
  RelayProfileUpsert,
  RelaySession,
  RelaySubscription,
  RelayUpload
} from '../relay/RelayContracts';

/** Persisted data boundary. RDB rows are never exposed outside an adapter. */
export interface ChatRepositoryPort {
  listSessions(): Promise<Array<ChatSession>>;
  getSession(sessionId: string): Promise<ChatSession | undefined>;
  saveSession(session: ChatSession): Promise<void>;
  deleteSession(sessionId: string): Promise<void>;
  clearSessions(): Promise<void>;
  listMessages(sessionId: string): Promise<Array<ChatMessage>>;
  saveMessages(messages: Array<ChatMessage>): Promise<void>;
  listAttachments(messageId: string): Promise<Array<Attachment>>;
  /** Source records remain separate from message text and are loaded by message identity. */
  listSearchSources(messageIds: Array<string>): Promise<Array<SearchSource>>;
  /** Safe tool progress is projected by assistant message for live and reopened timelines. */
  listToolActivities(messageIds: Array<string>): Promise<Array<ToolActivity>>;
  saveAttachments(attachments: Array<Attachment>): Promise<void>;
  saveSearchSources(sources: Array<SearchSource>): Promise<void>;
  saveToolActivities(activities: Array<ToolActivity>): Promise<void>;
  /** Creates the user record and streaming assistant placeholder as one unit. */
  createStreamingTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    ownerId: string
  ): Promise<void>;
  /** Restarts the existing assistant row; retry/regenerate never create a duplicate turn. */
  restartAssistantTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    ownerId: string
  ): Promise<boolean>;
  /** Checkpoints only the current streaming owner; it can never recreate or overwrite a later run. */
  checkpointAssistantDraft(messageId: string, ownerId: string, text: string, updatedAt: number): Promise<void>;
  finalizeAssistant(
    message: ChatMessage,
    sources: Array<SearchSource>,
    activities: Array<ToolActivity>,
    ownerId: string
  ): Promise<void>;
  recoverInterruptedStreams(): Promise<number>;
  /** Persists a new relay-owned placeholder and its idempotency key atomically. */
  createRelayTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    clientTurnId: string,
    profileRevision: number
  ): Promise<void>;
  /** Reuses an existing assistant row while replacing its idempotent relay binding. */
  restartRelayAssistantTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    clientTurnId: string,
    profileRevision: number
  ): Promise<boolean>;
  /** Saves current-turn upload identities before the idempotent job create call. */
  setRelayUploadIds(assistantMessageId: string, clientTurnId: string, uploadIds: Array<string>): Promise<void>;
  bindRelayJob(assistantMessageId: string, clientTurnId: string, job: RelayJobDescriptor): Promise<RelayJobBinding>;
  /** Persists Stop before a relay job id is available, so cold recovery cannot submit it. */
  requestRelayCancellation(assistantMessageId: string, clientTurnId: string, requestedAt: number): Promise<RelayJobBinding>;
  listRelayJobBindings(): Promise<Array<RelayJobBinding>>;
  /** Rebuilds only unbound, relay-release submissions for idempotent cold-start retry. */
  listRelaySubmissionCandidates(): Promise<Array<RelaySubmissionCandidate>>;
  /** Applies only the next event sequence with its text/summary/terminal row update in one transaction. */
  applyRelayEvent(binding: RelayJobBinding, event: RelayEvent, updatedAt: number): Promise<RelayEventApplyResult>;
  /** Records a successful terminal acknowledgement so cold start does not replay an already-acked job. */
  markRelayJobAcknowledged(binding: RelayJobBinding, acknowledgedAt: number): Promise<void>;
}

/**
 * An ephemeral, request-only image payload. It is deliberately absent from
 * chat entities and persistence contracts so Data URLs can never reach RDB.
 */
export interface RequestImageData {
  dataUrl: string;
}

export interface ChatRequestContract {
  baseUrl: string;
  selection: ModelSelection;
  history: Array<ChatMessage>;
  currentMessage: ChatMessage;
  /** Only attachments belonging to currentMessage may appear here. */
  currentImages: Array<RequestImageData>;
  /** The local assistant placeholder owns source and activity projections. */
  assistantMessageId: string;
  /**
   * Omitted only for compatibility with already-created test doubles. New
   * requests default to web search; the orchestrator sets false solely after
   * it has received a typed, explicit web-search incompatibility signal.
   */
  webSearchEnabled?: boolean;
}

export interface ResponseStreamObserver {
  onEvent(event: ResponseStreamEvent): void;
}

export interface RequestCancellation {
  cancel(): void;
}

/** Durable relay boundary. It owns no local persistence and never exposes raw JSON. */
export interface RelayChatPort {
  uploadImage(image: RequestImageData): Promise<RelayUpload>;
  createJob(input: RelayJobCreateInput): Promise<RelayJobDescriptor>;
  getJob(jobId: string): Promise<RelayJobDescriptor>;
  replay(jobId: string, afterSequence: number, observer: RelayEventObserver): Promise<RelaySubscription>;
  acknowledge(jobId: string, lastSequence: number): Promise<void>;
  cancel(jobId: string): Promise<RelayJobDescriptor>;
}

/** The access credential is process-local; only its opaque refresh value is securely persisted. */
export interface RelayAuthenticationPort {
  /** Deployment wiring, not a user-editable profile setting. */
  isConfigured(): boolean;
  restore(): Promise<RelayAuthenticationState>;
  register(email: string, password: string): Promise<RelayAuthenticationState>;
  login(email: string, password: string): Promise<RelayAuthenticationState>;
  signOut(): Promise<void>;
}

/** Relay profile metadata is safe to display; API keys are request-only replacement values. */
export interface RelayProfilePort {
  listProfiles(): Promise<Array<RelayProfile>>;
  /** Tests a draft against the relay without changing the saved server profile. */
  testProfile(profile: RelayProfileUpsert): Promise<RelayProfileValidationResult>;
  saveProfile(profile: RelayProfileUpsert): Promise<RelayProfile>;
  removeProfile(kind: ModelKind): Promise<void>;
}

/** Secure storage for a refresh credential only. No access token belongs in Preferences or RDB. */
export interface RefreshCredentialVaultPort {
  load(): Promise<string | undefined>;
  save(value: string): Promise<void>;
  clear(): Promise<void>;
}

/** Narrow Responses-only transport boundary; no provider registry is implied. */
export interface ResponsesNetworkPort {
  stream(request: ChatRequestContract, observer: ResponseStreamObserver): Promise<RequestCancellation>;
}

/** Creates bounded Data URLs only while one request is being assembled. */
export interface AttachmentRequestImagePort {
  encode(attachments: Array<Attachment>): Promise<Array<RequestImageData>>;
}

/** A safe runtime projection. Profiles retain fixed aliases/capabilities but receive editable metadata from Preferences. */
export interface ChatRuntimeSettings {
  baseUrl: string;
  profiles: Array<ModelProfile>;
  lastModelKind: ModelKind;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
  grokEffort: ReasoningEffort;
}

/** Chat may obtain request-safe metadata, but it can never obtain a credential value through this port. */
export interface ChatRuntimeSettingsPort {
  load(): Promise<ChatRuntimeSettings>;
  saveSelection(selection: ModelSelection): Promise<void>;
}

/** Lifecycle operations shared by the runtime and settings service. */
export interface ChatRuntimeLifecyclePort {
  clearAllChats(): Promise<void>;
  onBackground(): Promise<void>;
  /** Reloads the non-sensitive configured-model projection after settings change. */
  refreshConfiguration(): Promise<void>;
}

/** Secure key storage boundary. UI code may ask only for configured state. */
export interface ApiKeyVaultPort {
  has(modelKind: ModelKind): Promise<boolean>;
  set(modelKind: ModelKind, keyValue: string): Promise<void>;
  remove(modelKind: ModelKind): Promise<void>;
  getForRequest(modelKind: ModelKind): Promise<string | undefined>;
}

export interface MediaPort {
  pickImages(maximumCount: number): Promise<Array<Attachment>>;
  captureImage(): Promise<Attachment | undefined>;
  normalizeImage(sourcePath: string, messageId: string): Promise<Attachment>;
  removeCachedAttachment(attachment: Attachment): Promise<void>;
}

/** Used by adapters that need to report a recoverable port failure. */
export interface PortFailure {
  error: AppError;
}
