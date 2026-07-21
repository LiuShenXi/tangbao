import { ModelKind, ReasoningEffort } from '../../domain/model/ModelProfile';

/** UI-safe connection states. Credential values never appear in this contract. */
export type ConnectionStatus = 'idle' | 'testing' | 'connected' | 'failed';

/** A deliberately small, stable connection-test failure vocabulary. */
export type ConnectionFailureCategory = 'network' | 'auth' | 'timeout' | 'invalid' | 'unavailable';

export interface ConnectionTestInput {
  modelKind: ModelKind;
  baseUrl: string;
  modelId: string;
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
  baseUrl: string;
  terraModelId: string;
  terraDisplayName: string;
  solModelId: string;
  solDisplayName: string;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
  terraConfigured: boolean;
  solConfigured: boolean;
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
  baseUrl: string;
  terraModelId: string;
  terraDisplayName: string;
  solModelId: string;
  solDisplayName: string;
  terraEffort: ReasoningEffort;
  solEffort: ReasoningEffort;
  /** An empty field means retain the currently configured credential. */
  terraKey?: string;
  solKey?: string;
  /** Undefined means no endpoint/model/credential field was edited. */
  terraRevision?: number;
  solRevision?: number;
}

export class ConfigurationFailure extends Error {
  readonly code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'service_unavailable';

  constructor(code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'service_unavailable') {
    super(messageForConfigurationFailure(code));
    this.code = code;
  }
}

export function safeProbeMessage(category: ConnectionFailureCategory): string {
  switch (category) {
    case 'auth':
      return '认证未通过，请检查该模型的密钥。';
    case 'timeout':
      return '连接超时，请检查网络后重试。';
    case 'invalid':
      return '服务地址或模型配置无效。';
    case 'unavailable':
      return '服务暂不可用，请稍后重试。';
    case 'network':
      return '无法连接到服务，请检查网络和服务地址。';
  }
}

function messageForConfigurationFailure(code: 'not_tested' | 'save_failed' | 'invalid_draft' | 'service_unavailable'): string {
  if (code === 'not_tested') {
    return '请先测试并通过至少一个已填写模型的当前连接。';
  }
  if (code === 'invalid_draft') {
    return '请检查服务地址、模型信息和密钥输入。';
  }
  if (code === 'service_unavailable') {
    return '配置服务尚未准备好，请稍后重试。';
  }
  return '配置未能完整保存。请保留当前输入并重试。';
}
