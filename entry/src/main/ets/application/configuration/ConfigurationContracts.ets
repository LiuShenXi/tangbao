import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';

/** First-release account registration: success creates a signed-in relay session immediately. */
export interface RelayRegistrationInput {
  email: string;
  password: string;
}

export interface RelayLoginInput {
  email: string;
  password: string;
}

/** Success proves only an authenticated relay session, never its token or id. */
export interface RelayAuthenticationOutcome {
  signedIn: true;
}

/** UI-safe connection states. Credential values never appear in this contract. */
export type ConnectionStatus = 'idle' | 'testing' | 'connected' | 'failed';

/** A deliberately small, stable connection-test failure vocabulary. */
export type ConnectionFailureCategory = 'network' | 'auth' | 'timeout' | 'invalid' | 'unavailable';

export interface ConnectionTestInput {
  modelKind: ModelKind;
  baseUrl: string;
  modelId: string;
  displayName: string;
  effort: ReasoningEffort;
  /** A fresh field revision from the page; it contains no secret material. */
  revision: number;
  /** Present only while a user is replacing a credential in this visible page. */
  credentialOverride?: string;
}

export interface ConnectionTestResult {
  status: 'connected' | 'failed';
  category?: ConnectionFailureCategory;
  message: string;
}

/** Narrow transport boundary so use cases can be tested without NetworkKit. */
export interface ConnectionProbePort {
  probe(input: ConnectionTestInput): Promise<ConnectionTestResult>;
}

export interface SafeConfigurationSnapshot {
  models: Array<SafeModelConfiguration>;
}

/** Safe server projection. Base URL and model ID are bundled defaults, not editable text fields. */
export interface SafeModelConfiguration {
  modelKind: ModelKind;
  baseUrl: string;
  modelId: string;
  configured: boolean;
}

/** API keys are request-only values and are cleared from the page after save. */
export interface ModelSettingsInput {
  modelKind: ModelKind;
  baseUrl: string;
  modelId: string;
  /** The card revision that successfully completed validation. */
  revision: number;
  apiKey?: string;
}

export interface OnboardingCommitInput {
  baseUrl: string;
  /** Each model is an independent optional onboarding candidate. */
  terraKey?: string;
  solKey?: string;
  terraRevision?: number;
  solRevision?: number;
}

export interface SettingsCommitInput {
  models: Array<ModelSettingsInput>;
}

export class ConfigurationFailure extends Error {
  readonly code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'invalid_credentials' | 'service_unavailable';

  constructor(code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'invalid_credentials' | 'service_unavailable') {
    super(messageForConfigurationFailure(code));
    this.code = code;
  }
}

export function safeProbeMessage(category: ConnectionFailureCategory): string {
  switch (category) {
    case 'auth':
      return '\u8BA4\u8BC1\u672A\u901A\u8FC7\uFF0C\u8BF7\u68C0\u67E5\u8BE5\u6A21\u578B\u7684 API \u5BC6\u94A5\u3002';
    case 'timeout':
      return '\u8FDE\u63A5\u8D85\u65F6\uFF0C\u8BF7\u68C0\u67E5\u7F51\u7EDC\u540E\u91CD\u8BD5\u3002';
    case 'invalid':
      return '\u670D\u52A1\u5730\u5740\u6216\u6A21\u578B\u914D\u7F6E\u65E0\u6548\u3002';
    case 'unavailable':
      return '\u670D\u52A1\u6682\u4E0D\u53EF\u7528\uFF0C\u8BF7\u7A0D\u540E\u91CD\u8BD5\u3002';
    case 'network':
      return '\u65E0\u6CD5\u8FDE\u63A5\u5230\u670D\u52A1\uFF0C\u8BF7\u68C0\u67E5\u7F51\u7EDC\u548C\u670D\u52A1\u5730\u5740\u3002';
  }
}

function messageForConfigurationFailure(code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'invalid_credentials' | 'service_unavailable'): string {
  if (code === 'not_tested') {
    return '\u8BF7\u5148\u6D4B\u8BD5\u5E76\u901A\u8FC7\u81F3\u5C11\u4E00\u4E2A\u5DF2\u586B\u5199\u6A21\u578B\u7684\u5F53\u524D\u8FDE\u63A5\u3002';
  }
  if (code === 'invalid_draft') {
    return '\u8BF7\u68C0\u67E5\u670D\u52A1\u5730\u5740\u3001\u6A21\u578B\u4FE1\u606F\u548C API \u5BC6\u94A5\u8F93\u5165\u3002';
  }
  if (code === 'invalid_credentials') {
    return '\u90AE\u7BB1\u6216\u5BC6\u7801\u4E0D\u6B63\u786E\u3002';
  }
  if (code === 'service_unavailable') {
    return '\u914D\u7F6E\u670D\u52A1\u5C1A\u672A\u51C6\u5907\u597D\uFF0C\u8BF7\u7A0D\u540E\u91CD\u8BD5\u3002';
  }
  return '\u914D\u7F6E\u672A\u80FD\u5B8C\u6574\u4FDD\u5B58\u3002\u8BF7\u4FDD\u7559\u5F53\u524D\u8F93\u5165\u5E76\u91CD\u8BD5\u3002';
}
