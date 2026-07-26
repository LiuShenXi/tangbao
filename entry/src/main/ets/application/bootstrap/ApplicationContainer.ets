import { common } from '@kit.AbilityKit';
import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';
import { ChatRepositoryPort } from '../../domain/ports/ChatPorts';
import { AppPreferences } from '../../infrastructure/preferences/AppPreferences';
import { AttachmentCleanupWorker } from '../../infrastructure/persistence/AttachmentCleanupWorker';
import { AttachmentFileStore } from '../../infrastructure/persistence/AttachmentFileStore';
import { AttachmentDataUrlEncoder } from '../../infrastructure/media/AttachmentDataUrlEncoder';
import { HarmonyImageCodec } from '../../infrastructure/media/HarmonyImageCodec';
import { ImageNormalizer } from '../../infrastructure/media/ImageNormalizer';
import { SystemMediaPicker } from '../../infrastructure/media/SystemMediaPicker';
import { RelationalChatRepository } from '../../infrastructure/persistence/RelationalChatRepository';
import { TangbaoDatabase } from '../../infrastructure/persistence/TangbaoDatabase';
import { ApiKeyVault } from '../../infrastructure/security/ApiKeyVault';
import { RefreshTokenVault } from '../../infrastructure/security/ApiKeyVault';
import { ConnectionProbe } from '../../infrastructure/network/ConnectionProbe';
import { RelayClientConfiguration, RelayClientConfigurationPort } from '../../infrastructure/network/RelayClientConfiguration';
import { RelayNetworkAdapter } from '../../infrastructure/network/RelayNetworkAdapter';
import { DraftCheckpointController } from '../../infrastructure/persistence/DraftCheckpointController';
import { ConfigurationService } from '../configuration/ConfigurationService';
import { RelayChatRuntimeSettings } from '../chat/ChatRuntimeSettings';
import { ChatOrchestrator } from '../chat/ChatOrchestrator';
import { AttachmentDraftService } from '../media/AttachmentDraftService';
import { MediaAcquisitionService } from '../media/MediaAcquisitionService';
import { LocalUsageStatistics, RepositoryUsageHistoryReader } from '../usage/UsageStatistics';

/** A UI-safe startup projection: it contains configuration state, never values from secure storage. */
export interface ApplicationBootstrapState {
  onboardingRequired: boolean;
  /** A durable signed-in session is present but needs a later relay retry. */
  relayOffline: boolean;
  baseUrl: string;
  lastModelKind: ModelKind;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
  grokEffort: ReasoningEffort;
}

/**
 * Owns platform-backed adapters for the application lifetime. UI code receives
 * only ApplicationBootstrapState via AppStorage, never a Kit, Preferences
 * instance, Asset Store map, or credential value.
 */
export class ApplicationContainer {
  private readonly preferences: AppPreferences;
  private readonly vault: ApiKeyVault;
  private readonly relay: RelayNetworkAdapter;
  private readonly database: TangbaoDatabase;
  private readonly chatRepository: RelationalChatRepository;
  private readonly chatOrchestrator: ChatOrchestrator;
  private readonly configurationService: ConfigurationService;

  constructor(context: common.UIAbilityContext, relayConfiguration: RelayClientConfigurationPort = new RelayClientConfiguration()) {
    this.preferences = new AppPreferences(context);
    this.vault = new ApiKeyVault();
    this.relay = new RelayNetworkAdapter(relayConfiguration, new RefreshTokenVault());
    this.database = new TangbaoDatabase(context);
    const attachmentFiles = new AttachmentFileStore(context);
    const cleanup = new AttachmentCleanupWorker(this.database, attachmentFiles);
    this.chatRepository = new RelationalChatRepository(this.database, cleanup);
    const attachmentDraft = new AttachmentDraftService(
      new MediaAcquisitionService(
        new SystemMediaPicker(context, attachmentFiles),
        new ImageNormalizer(new HarmonyImageCodec(), attachmentFiles),
        attachmentFiles
      ),
      attachmentFiles
    );
    this.chatOrchestrator = new ChatOrchestrator(
      this.chatRepository,
      this.relay,
      new RelayChatRuntimeSettings(this.preferences, this.relay),
      new DraftCheckpointController(this.chatRepository),
      { draft: attachmentDraft, imageEncoder: new AttachmentDataUrlEncoder(context) }
    );
    this.configurationService = new ConfigurationService(
      this.preferences,
      this.vault,
      new ConnectionProbe(this.vault),
      this.chatRepository,
      this.chatOrchestrator,
      new LocalUsageStatistics(new RepositoryUsageHistoryReader(this.chatRepository)),
      this.relay,
      this.relay
    );
  }

  async initialize(): Promise<ApplicationBootstrapState> {
    await this.database.initialize();
    // Relay-bound rows remain active across restart; only an explicit relay
    // terminal event may decide their final local state.
    // Failed file removal is retained in attachment_cleanup and retried later;
    // it must not make the rest of local chat history unavailable at startup.
    try {
      await this.chatRepository.drainPendingAttachmentCleanup();
    } catch (_) {}
    const bootstrapSettings = await this.preferences.loadForBootstrap();
    const settings = bootstrapSettings.settings;
    const session = await this.relay.restore();
    if (session.signedIn) {
      await this.chatOrchestrator.recoverRelayJobs();
    }
    return {
      // A valid persisted HTTPS root plus at least one fixed Asset Store alias is
      // the only Ready condition. The key bytes never enter bootstrap state.
      onboardingRequired: !session.signedIn,
      relayOffline: session.offline === true,
      baseUrl: settings.baseUrl,
      lastModelKind: settings.lastModelKind,
      terraEffort: settings.terraEffort,
      solEffort: settings.solEffort,
      grokEffort: settings.grokEffort
    };
  }

  /** Application stores receive the domain port, never an RDB or FileIO handle. */
  getChatRepository(): ChatRepositoryPort {
    return this.chatRepository;
  }

  getConfigurationService(): ConfigurationService {
    return this.configurationService;
  }

  getChatOrchestrator(): ChatOrchestrator {
    return this.chatOrchestrator;
  }

}
