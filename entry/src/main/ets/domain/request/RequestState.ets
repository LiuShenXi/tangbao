import { AppError } from '../common/AppError';
import { SearchSource, TokenUsage } from '../chat/ChatEntities';

export type RequestPhase =
  | 'idle'
  | 'preparing'
  | 'thinking'
  | 'streaming'
  | 'searching'
  | 'completed'
  | 'failed'
  | 'cancelled'
  | 'interrupted';

export interface RequestState {
  phase: RequestPhase;
  requestId?: string;
  retryOf?: string;
  text: string;
  sources: Array<SearchSource>;
  /** The model rejected web_search and this response was retried tool-free. */
  searchUnavailable?: boolean;
  usage?: TokenUsage;
  error?: AppError;
}

export type RequestActionKind =
  | 'start'
  | 'reasoningStarted'
  | 'textDelta'
  | 'searchStarted'
  | 'searchFallback'
  | 'searchSources'
  | 'usageReceived'
  | 'completed'
  | 'failed'
  | 'cancelled'
  | 'interrupted'
  | 'retry'
  | 'reset';

/**
 * The reducer remains exhaustive over `kind`. Required fields are validated by
 * the action creator/decoder before dispatch because ArkTS forbids object
 * literal discriminated unions in domain declarations.
 */
export interface RequestAction {
  kind: RequestActionKind;
  requestId?: string;
  delta?: string;
  sources?: Array<SearchSource>;
  usage?: TokenUsage;
  error?: AppError;
  searchUnavailable?: boolean;
}

export function initialRequestState(): RequestState {
  return {
    phase: 'idle',
    text: '',
    sources: []
  };
}
