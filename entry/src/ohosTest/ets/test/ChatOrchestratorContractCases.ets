import {
  ChatIdGenerator,
  ChatOrchestrator,
  ChatClock,
  ChatUiScheduler,
  ScheduledChatUiUpdate
} from '../../../main/ets/application/chat/ChatOrchestrator';
import { appError } from '../../../main/ets/domain/common/AppError';
import {
  Attachment,
  ChatMessage,
  ChatSession,
  NormalizedImage,
  ResponseStreamEvent,
  SearchSource,
  ToolActivity
} from '../../../main/ets/domain/chat/ChatEntities';
import { ModelKind, ModelProfile, ModelSelection, ReasoningEffort, SOL_MODEL_PROFILE, TERRA_MODEL_PROFILE } from '../../../main/ets/domain/model/ModelProfile';
import {
  ChatRepositoryPort,
  AttachmentRequestImagePort,
  RequestImageData,
  ChatRequestContract,
  ChatRuntimeSettings,
  ChatRuntimeSettingsPort,
  RequestCancellation,
  ResponsesNetworkPort,
  ResponseStreamObserver
} from '../../../main/ets/domain/ports/ChatPorts';
import { AssistantDraftWriter, DraftCheckpointController, DraftCheckpointScheduler, ScheduledDraftTask } from '../../../main/ets/infrastructure/persistence/DraftCheckpointController';
import { ComposerAttachmentDraftPort, FinalizedAttachmentDraft } from '../../../main/ets/application/media/AttachmentDraftService';
import { MediaAcquisitionResult } from '../../../main/ets/application/media/MediaAcquisitionService';

class TestClock implements ChatClock {
  private value = 100;

  now(): number {
    this.value += 1;
    return this.value;
  }
}

class TestIds implements ChatIdGenerator {
  private nextValue = 1;

  next(): string {
    const value = 'id-' + this.nextValue.toString();
    this.nextValue += 1;
    return value;
  }
}

class TestScheduledTask implements ScheduledChatUiUpdate, ScheduledDraftTask {
  private readonly task: () => void;
  cancelled = false;

  constructor(task: () => void) {
    this.task = task;
  }

  cancel(): void {
    this.cancelled = true;
  }

  fire(): void {
    if (!this.cancelled) {
      this.task();
    }
  }
}

class TestScheduler implements ChatUiScheduler, DraftCheckpointScheduler {
  readonly delays: Array<number> = [];
  readonly tasks: Array<TestScheduledTask> = [];

  schedule(delayMs: number, task: () => void): TestScheduledTask {
    this.delays.push(delayMs);
    const scheduled = new TestScheduledTask(task);
    this.tasks.push(scheduled);
    return scheduled;
  }

  fireAll(): void {
    for (let index = 0; index < this.tasks.length; index += 1) {
      this.tasks[index].fire();
    }
  }
}

class TestCancellation implements RequestCancellation {
  cancelled = false;

  cancel(): void {
    this.cancelled = true;
  }
}

class FakeNetwork implements ResponsesNetworkPort {
  readonly requests: Array<ChatRequestContract> = [];
  private observer: ResponseStreamObserver | undefined = undefined;
  readonly cancellation: TestCancellation = new TestCancellation();

  async stream(request: ChatRequestContract, observer: ResponseStreamObserver): Promise<RequestCancellation> {
    this.requests.push(request);
    this.observer = observer;
    return this.cancellation;
  }

  emit(event: ResponseStreamEvent): void {
    if (this.observer !== undefined) {
      this.observer.onEvent(event);
    }
  }
}

class FakeSettings implements ChatRuntimeSettingsPort {
  readonly saved: Array<ModelSelection> = [];
  private readonly settings: ChatRuntimeSettings;

  constructor() {
    this.settings = {
      baseUrl: 'https://example.com/v1',
      profiles: [copyProfile(TERRA_MODEL_PROFILE), copyProfile(SOL_MODEL_PROFILE)],
      lastModelKind: 'terra',
      terraEffort: 'medium',
      solEffort: 'medium'
    };
  }

  async load(): Promise<ChatRuntimeSettings> {
    return {
      baseUrl: this.settings.baseUrl,
      profiles: [copyProfile(this.settings.profiles[0]), copyProfile(this.settings.profiles[1])],
      lastModelKind: this.settings.lastModelKind,
      terraEffort: this.settings.terraEffort,
      solEffort: this.settings.solEffort
    };
  }

  async saveSelection(selection: ModelSelection): Promise<void> {
    this.saved.push(selection);
    this.settings.lastModelKind = selection.profile.kind;
    if (selection.profile.kind === 'terra') {
      this.settings.terraEffort = selection.effort;
    } else {
      this.settings.solEffort = selection.effort;
    }
  }
}

class FakeAttachmentDraft implements ComposerAttachmentDraftPort {
  private sessionId: string | undefined = undefined;
  private attachments: Array<NormalizedImage> = [];

  async begin(sessionId: string): Promise<void> {
    this.sessionId = sessionId;
    this.attachments = [];
  }

  list(): Array<NormalizedImage> {
    return this.attachments.slice();
  }

  async addPhotos(): Promise<MediaAcquisitionResult> {
    const image = draftImage('draft-photo', 'photo', this.requireSession());
    this.attachments.push(image);
    return { kind: 'added', attachments: [image] };
  }

  async addCameraPhoto(): Promise<MediaAcquisitionResult> {
    const image = draftImage('draft-camera', 'camera', this.requireSession());
    this.attachments.push(image);
    return { kind: 'added', attachments: [image] };
  }

  async remove(attachmentId: string): Promise<boolean> {
    for (let index = 0; index < this.attachments.length; index += 1) {
      if (this.attachments[index].id === attachmentId) {
        this.attachments.splice(index, 1);
        return true;
      }
    }
    return false;
  }

  async discard(): Promise<void> {
    this.sessionId = undefined;
    this.attachments = [];
  }

  finalize(messageId: string): FinalizedAttachmentDraft {
    const sessionId = this.sessionId;
    if (sessionId === undefined) {
      throw new Error('missing draft session');
    }
    const result: Array<Attachment> = [];
    for (let index = 0; index < this.attachments.length; index += 1) {
      const image = this.attachments[index];
      result.push({
        id: image.id,
        messageId: messageId,
        origin: image.origin,
        mimeType: image.mimeType,
        normalizedPath: image.normalizedPath,
        thumbnailPath: image.thumbnailPath,
        width: image.width,
        height: image.height,
        byteSize: image.byteSize,
        createdAt: image.createdAt
      });
    }
    this.sessionId = undefined;
    this.attachments = [];
    return { sessionId: sessionId, attachments: result };
  }

  async restore(finalized: FinalizedAttachmentDraft): Promise<void> {
    this.sessionId = finalized.sessionId;
    this.attachments = finalized.attachments.map((attachment: Attachment): NormalizedImage => ({
      id: attachment.id,
      origin: attachment.origin,
      mimeType: attachment.mimeType,
      normalizedPath: attachment.normalizedPath,
      thumbnailPath: attachment.thumbnailPath,
      width: attachment.width,
      height: attachment.height,
      byteSize: attachment.byteSize,
      createdAt: attachment.createdAt
    }));
  }

  private requireSession(): string {
    if (this.sessionId === undefined) {
      throw new Error('missing draft session');
    }
    return this.sessionId;
  }
}

class FakeAttachmentEncoder implements AttachmentRequestImagePort {
  readonly calls: Array<Array<Attachment>> = [];

  async encode(attachments: Array<Attachment>): Promise<Array<RequestImageData>> {
    this.calls.push(attachments.slice());
    const result: Array<RequestImageData> = [];
    for (let index = 0; index < attachments.length; index += 1) {
      result.push({ dataUrl: 'data:image/jpeg;base64,AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' });
    }
    return result;
  }
}

class FakeRepository implements ChatRepositoryPort, AssistantDraftWriter {
  readonly sessions: Map<string, ChatSession> = new Map<string, ChatSession>();
  readonly messages: Map<string, Array<ChatMessage>> = new Map<string, Array<ChatMessage>>();
  readonly attachments: Map<string, Array<Attachment>> = new Map<string, Array<Attachment>>();
  readonly sources: Array<SearchSource> = [];
  readonly events: Array<string> = [];
  finalizedSources: Array<SearchSource> = [];
  finalizedActivities: Array<ToolActivity> = [];
  clearCount = 0;
  restartAllowed = true;
  failCreate = false;

  async listSessions(): Promise<Array<ChatSession>> {
    const result: Array<ChatSession> = [];
    for (const session of this.sessions.values()) {
      result.push(session);
    }
    return result;
  }

  async getSession(sessionId: string): Promise<ChatSession | undefined> {
    return this.sessions.get(sessionId);
  }

  async saveSession(session: ChatSession): Promise<void> {
    this.sessions.set(session.id, session);
  }

  async deleteSession(sessionId: string): Promise<void> {
    this.sessions.delete(sessionId);
    this.messages.delete(sessionId);
    this.events.push('delete');
  }

  async clearSessions(): Promise<void> {
    this.sessions.clear();
    this.messages.clear();
    this.clearCount += 1;
    this.events.push('clear');
  }

  async listMessages(sessionId: string): Promise<Array<ChatMessage>> {
    return (this.messages.get(sessionId) ?? []).slice();
  }

  async saveMessages(messages: Array<ChatMessage>): Promise<void> {}
  async listAttachments(messageId: string): Promise<Array<Attachment>> { return (this.attachments.get(messageId) ?? []).slice(); }
  async listSearchSources(messageIds: Array<string>): Promise<Array<SearchSource>> {
    const result: Array<SearchSource> = [];
    for (let index = 0; index < this.sources.length; index += 1) {
      if (messageIds.indexOf(this.sources[index].messageId) >= 0) {
        result.push(this.sources[index]);
      }
    }
    return result;
  }
  async saveAttachments(_attachments: Array<Attachment>): Promise<void> {}
  async saveSearchSources(_sources: Array<SearchSource>): Promise<void> {}
  async saveToolActivities(_activities: Array<ToolActivity>): Promise<void> {}

  async createStreamingTurn(
    session: ChatSession,
    userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    attachments: Array<Attachment>,
    _ownerId: string
  ): Promise<void> {
    if (this.failCreate) {
      throw new Error('fixture create failure');
    }
    this.sessions.set(session.id, session);
    this.attachments.set(userMessage.id, attachments.slice());
    const existing = this.messages.get(session.id) ?? [];
    this.messages.set(session.id, existing.concat([userMessage, assistantPlaceholder]));
    this.events.push('create');
  }

  async restartAssistantTurn(
    session: ChatSession,
    _userMessage: ChatMessage,
    assistantPlaceholder: ChatMessage,
    _ownerId: string
  ): Promise<boolean> {
    if (!this.restartAllowed) {
      return false;
    }
    this.sessions.set(session.id, session);
    const existing = this.messages.get(session.id) ?? [];
    const next: Array<ChatMessage> = [];
    for (let index = 0; index < existing.length; index += 1) {
      next.push(existing[index].id === assistantPlaceholder.id ? assistantPlaceholder : existing[index]);
    }
    this.messages.set(session.id, next);
    this.events.push('restart');
    return true;
  }

  async checkpointAssistantDraft(messageId: string, _ownerId: string, _text: string, _updatedAt: number): Promise<void> {
    this.events.push('checkpoint:' + messageId);
  }

  async finalizeAssistant(message: ChatMessage, sources: Array<SearchSource>, activities: Array<ToolActivity>, _ownerId: string): Promise<void> {
    this.finalizedSources = sources.slice();
    for (let index = this.sources.length - 1; index >= 0; index -= 1) {
      if (this.sources[index].messageId === message.id) {
        this.sources.splice(index, 1);
      }
    }
    for (let index = 0; index < sources.length; index += 1) {
      this.sources.push(sources[index]);
    }
    this.finalizedActivities = activities.slice();
    const existing = this.messages.get(message.sessionId) ?? [];
    const next: Array<ChatMessage> = [];
    for (let index = 0; index < existing.length; index += 1) {
      next.push(existing[index].id === message.id ? message : existing[index]);
    }
    this.messages.set(message.sessionId, next);
    this.events.push('final:' + message.status);
  }

  async recoverInterruptedStreams(): Promise<number> { return 0; }
}

interface Fixture {
  orchestrator: ChatOrchestrator;
  repository: FakeRepository;
  network: FakeNetwork;
  settings: FakeSettings;
  scheduler: TestScheduler;
  draft: FakeAttachmentDraft | undefined;
  imageEncoder: FakeAttachmentEncoder | undefined;
}

function fixture(withMedia: boolean = false): Fixture {
  const repository = new FakeRepository();
  const network = new FakeNetwork();
  const settings = new FakeSettings();
  const scheduler = new TestScheduler();
  const draft = withMedia ? new FakeAttachmentDraft() : undefined;
  const imageEncoder = withMedia ? new FakeAttachmentEncoder() : undefined;
  return {
    orchestrator: new ChatOrchestrator(
      repository,
      network,
      settings,
      new DraftCheckpointController(repository, scheduler),
      draft === undefined || imageEncoder === undefined ? undefined : { draft: draft, imageEncoder: imageEncoder },
      new TestIds(),
      new TestClock(),
      scheduler
    ),
    repository: repository,
    network: network,
    settings: settings,
    scheduler: scheduler,
    draft: draft,
    imageEncoder: imageEncoder
  };
}

export async function verifyF3CreatesTurnWithSafeSettingsAndDynamicSnapshots(): Promise<void> {
  const value = fixture();
  const accepted = await value.orchestrator.send({ text: '第一条问题', modelKind: 'sol', effort: 'xhigh' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(accepted && snapshot.session !== undefined && snapshot.session.title === '第一条问题', 'The first question must create a deterministic local title.');
  assertCondition(snapshot.messages.length === 2 && snapshot.messages[0].status === 'completed' && snapshot.messages[1].status === 'streaming', 'A new turn must contain completed user and empty streaming assistant rows.');
  assertCondition(snapshot.messages[1].modelKind === 'sol' && snapshot.messages[1].reasoningEffort === 'xhigh', 'The assistant must snapshot selected model and effort.');
  assertCondition(value.network.requests.length === 1 && value.network.requests[0].baseUrl === 'https://example.com/v1' && value.network.requests[0].history.length === 0, 'The text stream must receive only safe settings and no target-turn history.');
  assertCondition(JSON.stringify(snapshot).indexOf('fixture-secret') < 0, 'View state must not expose plaintext credentials.');
}

export async function verifyF3SnapshotsEverySupportedModelEffortCombination(): Promise<void> {
  const kinds: Array<ModelKind> = ['terra', 'sol'];
  const efforts: Array<ReasoningEffort> = ['medium', 'high', 'xhigh'];
  for (let kindIndex = 0; kindIndex < kinds.length; kindIndex += 1) {
    for (let effortIndex = 0; effortIndex < efforts.length; effortIndex += 1) {
      const value = fixture();
      await value.orchestrator.send({ text: kinds[kindIndex] + '-' + efforts[effortIndex], modelKind: kinds[kindIndex], effort: efforts[effortIndex] });
      await settle();
      const assistant = value.orchestrator.getSnapshot().messages[1];
      assertCondition(
        assistant.modelKind === kinds[kindIndex] && assistant.reasoningEffort === efforts[effortIndex] &&
        value.network.requests[0].selection.profile.kind === kinds[kindIndex] && value.network.requests[0].selection.effort === efforts[effortIndex],
        'Every approved model/effort combination must snapshot identically for persistence and transport.'
      );
    }
  }
}

export async function verifyF3CompletesAfterCheckpointAndCoalescesUi(): Promise<void> {
  const value = fixture();
  let published = 0;
  value.orchestrator.subscribe((): void => { published += 1; });
  await value.orchestrator.send({ text: '请回答' });
  await settle();
  value.network.emit({ kind: 'reasoningStarted' });
  value.network.emit({ kind: 'textDelta', delta: '答' });
  value.network.emit({ kind: 'textDelta', delta: '案' });
  await settle();
  assertCondition(value.scheduler.delays.indexOf(50) >= 0, 'Streaming UI changes must be coalesced on the 50 ms publisher.');
  assertCondition(published === 2, 'Coalesced streaming changes must not synchronously notify every event.');
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  const checkpointIndex = indexOfPrefix(value.repository.events, 'checkpoint:');
  const finalIndex = indexOfPrefix(value.repository.events, 'final:completed');
  assertCondition(snapshot.request.phase === 'completed' && snapshot.messages[1].text === '答案' && snapshot.messages[1].status === 'completed', 'Completion must persist the final text without waiting for [DONE].');
  assertCondition(checkpointIndex >= 0 && checkpointIndex < finalIndex, 'Completion must flush the checkpoint before finalization.');
}

export async function verifyF3StopCancelsAndFinalizesPartialText(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'stop me' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'partial' });
  await settle();
  assertCondition(await value.orchestrator.stop(), 'An active stream must be stoppable.');
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(value.network.cancellation.cancelled && snapshot.request.phase === 'cancelled' && snapshot.messages[1].status === 'cancelled' && snapshot.messages[1].text === 'partial', 'Stop must cancel transport and retain the partial answer as cancelled.');
}

export async function verifyF3MapsFailureToSafeManualRetryState(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'failure' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('authentication', 'Authentication failed. Check this model credential.', false, 'http_401') });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(snapshot.request.phase === 'failed' && snapshot.request.error?.kind === 'authentication' && snapshot.messages[1].status === 'failed', 'Provider failures must become safe terminal states with manual retry only.');
}

export async function verifyF3RetryReusesIdsAndExcludesTargetHistory(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'again' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('networkUnavailable', 'Unable to reach the service.', true, 'network') });
  await settle();
  const before = value.orchestrator.getSnapshot();
  assertCondition(await value.orchestrator.restartAssistant(before.messages[1].id), 'A failed assistant must allow manual retry.');
  await settle();
  const after = value.orchestrator.getSnapshot();
  assertCondition(after.messages.length === 2 && after.messages[0].id === before.messages[0].id && after.messages[1].id === before.messages[1].id, 'Manual retry must reuse the same user and assistant rows.');
  assertCondition(value.network.requests.length === 2 && value.network.requests[1].history.length === 0, 'Retry history must exclude the target user/assistant turn.');
}

export async function verifyF3RegenerateReusesCompletedIds(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'regenerate' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'old' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const before = value.orchestrator.getSnapshot();
  assertCondition(await value.orchestrator.restartAssistant(before.messages[1].id), 'A completed assistant must allow regenerate.');
  await settle();
  const after = value.orchestrator.getSnapshot();
  assertCondition(after.messages[1].id === before.messages[1].id && after.messages[1].text === '' && after.messages[1].status === 'streaming', 'Regenerate must clear the same assistant row rather than branch history.');
}

export async function verifyF3RejectsDoubleSendWhileOneRunOwnsProcess(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'first' }), 'The first send must start.');
  assertCondition(!await value.orchestrator.send({ text: 'second' }), 'A second send must be rejected while one process-wide run is active.');
  assertCondition(value.repository.events.filter((event: string): boolean => event === 'create').length === 1, 'Double send must not create duplicate records.');
}

export async function verifyF3BackgroundInterruptsAndLateEventsCannotResurrect(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'background' });
  await settle();
  value.network.emit({ kind: 'textDelta', delta: 'before' });
  await settle();
  await value.orchestrator.onBackground();
  value.network.emit({ kind: 'textDelta', delta: 'late' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(snapshot.request.phase === 'interrupted' && snapshot.messages[1].status === 'interrupted' && snapshot.messages[1].text === 'before', 'Background must interrupt, not resume, and ignore late stream callbacks.');
}

export async function verifyF3ClearInvalidatesRunBeforeRowsAndUi(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'clear' });
  await settle();
  await value.orchestrator.clearAllChats();
  value.network.emit({ kind: 'textDelta', delta: 'late' });
  value.network.emit({ kind: 'completed' });
  await settle();
  const snapshot = value.orchestrator.getSnapshot();
  assertCondition(value.network.cancellation.cancelled && value.repository.clearCount === 1 && snapshot.messages.length === 0 && snapshot.request.phase === 'idle', 'Clear must cancel run/checkpoint and prevent late callbacks from restoring data or UI.');
}

export async function verifyG1PersistsPerModelEffortAndDefersModelChangeToNextRequest(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol', effort: 'xhigh' }), 'Sol selection must be accepted while idle.');
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'terra', effort: 'high' }), 'Terra selection must keep its own effort.');
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol' }), 'Switching back must restore the saved Sol effort.');
  assertCondition(value.orchestrator.getSnapshot().selection?.profile.kind === 'sol' && value.orchestrator.getSnapshot().selection?.effort === 'xhigh', 'Per-model effort must survive model switches.');
  await value.orchestrator.send({ text: 'current request', modelKind: 'terra', effort: 'medium' });
  await settle();
  assertCondition(await value.orchestrator.selectModel({ modelKind: 'sol' }), 'A model change during a run must prepare only the next request.');
  assertCondition(
    value.network.requests[0].selection.profile.kind === 'terra' && value.orchestrator.getSnapshot().selection?.profile.kind === 'sol',
    'The active transport snapshot must stay Terra while the page selection advances to Sol.'
  );
  assertCondition(
    value.orchestrator.getSnapshot().session?.modelKind === 'terra',
    'Changing the next-request selection must not relabel the active session before that model has sent a turn.'
  );
}

export async function verifyG3ListsRenamesDeletesAndReopensFullHistoryWhenIdle(): Promise<void> {
  const value = fixture();
  const older: ChatSession = { id: 'older', title: '旧会话', modelKind: 'terra', createdAt: 1, updatedAt: 10 };
  const newest: ChatSession = { id: 'newest', title: '新会话', modelKind: 'sol', createdAt: 2, updatedAt: 20 };
  value.repository.sessions.set(older.id, older);
  value.repository.sessions.set(newest.id, newest);
  value.repository.messages.set(newest.id, [
    completedUser('user-history', newest.id, '历史问题', 2),
    completedAssistant('assistant-history', newest.id, '历史回答', 3)
  ]);
  value.repository.sources.push({
    id: 'source-history', messageId: 'assistant-history', title: 'History source',
    url: 'https://example.com/history', domain: 'example.com'
  });
  const sessions = await value.orchestrator.listSessions();
  assertCondition(sessions.length === 2 && sessions[0].id === newest.id, 'Drawer sessions must be sorted by most recent update.');
  assertCondition(await value.orchestrator.openSession(newest.id), 'An idle drawer action must reopen the chosen session.');
  assertCondition(value.orchestrator.getSnapshot().messages.length === 2, 'Reopen must load the complete local session history, not only a preview.');
  assertCondition(
    value.orchestrator.getSnapshot().messageSources.length === 1 &&
    value.orchestrator.getSnapshot().messageSources[0].messageId === 'assistant-history',
    'Reopening history must restore typed sources through a message-id projection.'
  );
  assertCondition(await value.orchestrator.renameSession(newest.id, '已重命名会话'), 'Idle rename must persist through the runtime boundary.');
  assertCondition((await value.orchestrator.listSessions())[0].title === '已重命名会话', 'Renamed session title must appear in the next sorted drawer projection.');
  assertCondition(await value.orchestrator.deleteSession(newest.id), 'Idle delete must be accepted.');
  assertCondition((await value.orchestrator.listSessions()).length === 1 && value.orchestrator.getSnapshot().messages.length === 0, 'Deleting the open session must clear the visible projection without affecting other history.');
}

export async function verifyI1OrdinaryResponsesKeepSearchAvailableButPersistNoActivity(): Promise<void> {
  const value = fixture();
  assertCondition(await value.orchestrator.send({ text: 'explain a stable concept' }), 'An ordinary request must start.');
  await settle();
  assertCondition(value.network.requests.length === 1 && value.network.requests[0].webSearchEnabled === true, 'Every normal request must declare automatic web search before the model decides whether to use it.');
  value.network.emit({ kind: 'textDelta', delta: 'local answer' });
  value.network.emit({ kind: 'completed' });
  await settle();
  assertCondition(value.repository.finalizedSources.length === 0 && value.repository.finalizedActivities.length === 0, 'A model choice not to search must not invent sources or tool activity.');
}

export async function verifyI2SearchEventsPersistSafeSourcesAndActivity(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'latest news' });
  await settle();
  value.network.emit({ kind: 'searchStarted', searchAction: 'search', query: 'latest news' });
  value.network.emit({
    kind: 'searchSources',
    sources: [{
      id: 'source-1', messageId: value.orchestrator.getSnapshot().messages[1].id,
      title: 'Example News', url: 'https://example.com/news', domain: 'example.com', citationStart: 0, citationEnd: 8
    }]
  });
  value.network.emit({ kind: 'completed' });
  await settle();
  assertCondition(value.repository.finalizedSources.length === 1 && value.repository.finalizedSources[0].url === 'https://example.com/news', 'Decoded safe search sources must survive finalization.');
  assertCondition(value.repository.finalizedActivities.length === 1 && value.repository.finalizedActivities[0].status === 'completed', 'A real search must persist a concise completed tool activity.');
}

export async function verifyI3RetriesOnlyExplicitSearchIncompatibilityOnce(): Promise<void> {
  const value = fixture();
  await value.orchestrator.send({ text: 'search capability' });
  await settle();
  value.network.emit({ kind: 'failed', error: appError('searchUnsupported', 'Search is unavailable.', false, 'web_search_unsupported') });
  await settle();
  assertCondition(
    value.network.requests.length === 2 && value.network.requests[0].webSearchEnabled === true && value.network.requests[1].webSearchEnabled === false,
    'Only an explicit web-search incompatibility may start one tool-free retry.'
  );
  assertCondition(value.orchestrator.getSnapshot().request.searchUnavailable === true, 'The view state must tell the UI that the retry has no network access.');
  value.network.emit({ kind: 'failed', error: appError('searchUnsupported', 'Search is unavailable.', false, 'web_search_unsupported') });
  await settle();
  assertCondition(value.network.requests.length === 2 && value.orchestrator.getSnapshot().request.phase === 'failed', 'A tool-free retry must never issue a third request.');
  assertCondition(value.repository.finalizedActivities.length === 1 && value.repository.finalizedActivities[0].status === 'failed', 'The fallback explanation must be persisted as a safe tool activity summary.');
}

export async function verifyI3DoesNotMisclassifyAuthenticationRateOrGenericInvalidRequest(): Promise<void> {
  const errors = [
    appError('authentication', 'Authentication failed.', false, 'http_401'),
    appError('rateLimited', 'Rate limited.', true, 'http_429'),
    appError('invalidRequest', 'The request was rejected.', false, 'invalid_request_error')
  ];
  for (let index = 0; index < errors.length; index += 1) {
    const value = fixture();
    await value.orchestrator.send({ text: 'do not downgrade' });
    await settle();
    value.network.emit({ kind: 'failed', error: errors[index] });
    await settle();
    assertCondition(value.network.requests.length === 1 && value.orchestrator.getSnapshot().request.phase === 'failed', 'Authentication, rate limits, and general invalid requests must remain normal failures.');
  }
}

export async function verifyH3SendsOnlyCurrentDraftImagesAndRetriesWithoutNewFiles(): Promise<void> {
  const value = fixture(true);
  assertCondition(value.draft !== undefined && value.imageEncoder !== undefined, 'The media fixture must provide a local composer and request encoder.');
  const picked = await value.orchestrator.addDraftPhotos();
  assertCondition(picked.kind === 'added' && value.orchestrator.listDraftAttachments().length === 1,
    'Photo acquisition must keep one normalized attachment in the unsent composer draft.');
  assertCondition(await value.orchestrator.send({ text: '' }), 'An image-only current message must be accepted.');
  await settle();
  const initial = value.network.requests[0];
  assertCondition(initial.currentImages.length === 1 && initial.history.length === 0 && initial.currentMessage.text === '',
    'Only the current user draft may become an in-memory input image; history remains text-only.');
  const user = value.orchestrator.getSnapshot().messages[0];
  assertCondition(
    (value.repository.attachments.get(user.id) ?? []).length === 1 && value.orchestrator.listDraftAttachments().length === 0,
    'A successful send must transfer the existing normalized file into the user record and clear only the composer draft.'
  );
  value.network.emit({ kind: 'failed', error: appError('networkUnavailable', 'Unable to reach the service.', true, 'network') });
  await settle();
  const assistant = value.orchestrator.getSnapshot().messages[1];
  assertCondition(await value.orchestrator.restartAssistant(assistant.id), 'The image turn must permit an ordinary manual retry.');
  await settle();
  assertCondition(
    value.network.requests.length === 2 && value.network.requests[1].currentImages.length === 1 &&
    (value.repository.attachments.get(user.id) ?? []).length === 1 && value.imageEncoder!.calls.length === 2,
    'Retry must re-encode the one persisted normalized image without creating another local attachment file or record.'
  );
}

export async function verifyH3RestoresDraftWhenTurnPersistenceFails(): Promise<void> {
  const value = fixture(true);
  assertCondition(value.draft !== undefined, 'The media fixture must provide a local composer.');
  await value.orchestrator.addDraftCameraPhoto();
  value.repository.failCreate = true;
  assertCondition(!await value.orchestrator.send({ text: 'keep draft' }), 'A failed local turn transaction must reject before streaming.');
  assertCondition(value.orchestrator.listDraftAttachments().length === 1 && value.network.requests.length === 0,
    'A rejected local transaction must restore the current normalized draft instead of losing or duplicating its files.');
}

function copyProfile(profile: ModelProfile): ModelProfile {
  return {
    kind: profile.kind,
    modelId: profile.modelId,
    displayName: profile.displayName,
    keyAlias: profile.keyAlias,
    supportsVision: profile.supportsVision,
    supportsWebSearch: profile.supportsWebSearch,
    supportedEfforts: profile.supportedEfforts.slice()
  };
}

function completedUser(id: string, sessionId: string, text: string, createdAt: number): ChatMessage {
  return {
    id: id,
    sessionId: sessionId,
    role: 'user',
    text: text,
    status: 'completed',
    createdAt: createdAt,
    updatedAt: createdAt
  };
}

function completedAssistant(id: string, sessionId: string, text: string, createdAt: number): ChatMessage {
  return {
    id: id,
    sessionId: sessionId,
    role: 'assistant',
    text: text,
    status: 'completed',
    modelKind: 'sol',
    modelId: 'gpt-5.6-sol',
    reasoningEffort: 'medium',
    createdAt: createdAt,
    updatedAt: createdAt
  };
}

function draftImage(id: string, origin: 'photo' | 'camera', sessionId: string): NormalizedImage {
  return {
    id: id,
    origin: origin,
    mimeType: 'image/jpeg',
    normalizedPath: 'attachments/' + sessionId + '/' + id + '.jpg',
    thumbnailPath: 'attachments/' + sessionId + '/' + id + '-thumb.jpg',
    width: 32,
    height: 32,
    byteSize: 512,
    createdAt: 1
  };
}

function indexOfPrefix(values: Array<string>, prefix: string): number {
  for (let index = 0; index < values.length; index += 1) {
    if (values[index].indexOf(prefix) === 0) {
      return index;
    }
  }
  return -1;
}

async function settle(): Promise<void> {
  for (let index = 0; index < 32; index += 1) {
    await Promise.resolve();
  }
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface ChatOrchestratorContractCase {
  name: string;
  verify: () => Promise<void>;
}

export const CHAT_ORCHESTRATOR_CONTRACT_CASES: Array<ChatOrchestratorContractCase> = [
  { name: 'creates a new turn from safe dynamic settings', verify: verifyF3CreatesTurnWithSafeSettingsAndDynamicSnapshots },
  { name: 'snapshots every approved model and effort combination', verify: verifyF3SnapshotsEverySupportedModelEffortCombination },
  { name: 'coalesces UI updates and checkpoints before completion', verify: verifyF3CompletesAfterCheckpointAndCoalescesUi },
  { name: 'stops and finalizes partial text as cancelled', verify: verifyF3StopCancelsAndFinalizesPartialText },
  { name: 'maps safe failures to manual retry state', verify: verifyF3MapsFailureToSafeManualRetryState },
  { name: 'retries with the same ids and excludes target history', verify: verifyF3RetryReusesIdsAndExcludesTargetHistory },
  { name: 'regenerates completed replies without branching rows', verify: verifyF3RegenerateReusesCompletedIds },
  { name: 'rejects double sends while one run is active', verify: verifyF3RejectsDoubleSendWhileOneRunOwnsProcess },
  { name: 'interrupts background runs and ignores late events', verify: verifyF3BackgroundInterruptsAndLateEventsCannotResurrect },
  { name: 'clears active chat state without late resurrection', verify: verifyF3ClearInvalidatesRunBeforeRowsAndUi },
  { name: 'persists per-model effort and defers model changes to the next request', verify: verifyG1PersistsPerModelEffortAndDefersModelChangeToNextRequest },
  { name: 'lists renames deletes and reopens full session history while idle', verify: verifyG3ListsRenamesDeletesAndReopensFullHistoryWhenIdle },
  { name: 'keeps ordinary responses free of invented search activity', verify: verifyI1OrdinaryResponsesKeepSearchAvailableButPersistNoActivity },
  { name: 'persists real search sources and concise tool activity', verify: verifyI2SearchEventsPersistSafeSourcesAndActivity },
  { name: 'retries explicit search incompatibility exactly once', verify: verifyI3RetriesOnlyExplicitSearchIncompatibilityOnce },
  { name: 'does not downgrade authentication rate or generic request failures', verify: verifyI3DoesNotMisclassifyAuthenticationRateOrGenericInvalidRequest },
  { name: 'sends only current draft images and retries without duplicating files', verify: verifyH3SendsOnlyCurrentDraftImagesAndRetriesWithoutNewFiles },
  { name: 'restores image drafts when local turn persistence fails', verify: verifyH3RestoresDraftWhenTurnPersistenceFails }
];
