import { AppError } from '../domain/common/AppError';
import { RequestAction, RequestPhase, RequestState, initialRequestState } from '../domain/request/RequestState';

/**
 * The only request-lifecycle transition table. UI and network adapters emit
 * typed actions; neither owns a second copy of these phase rules.
 */
export function reduceRequestState(state: RequestState, action: RequestAction): RequestState {
  switch (action.kind) {
    case 'start':
      return state.phase === 'idle' && action.requestId !== undefined ? preparing(action.requestId, undefined, action.searchUnavailable) : state;
    case 'retry':
      return canRetry(state.phase) && action.requestId !== undefined
        ? preparing(action.requestId, state.requestId, action.searchUnavailable)
        : state;
    case 'reasoningStarted':
      return action.requestId !== undefined && isActiveRequest(state, action.requestId) ? withPhase(state, 'thinking') : state;
    case 'generationStarted':
      return action.requestId !== undefined && isActiveRequest(state, action.requestId) ? withPhase(state, 'streaming') : state;
    case 'textDelta':
      return action.requestId !== undefined && action.delta !== undefined && isActiveRequest(state, action.requestId)
        ? {
          phase: 'streaming',
          requestId: state.requestId,
          retryOf: state.retryOf,
          text: state.text + action.delta,
          sources: state.sources,
          searchUnavailable: state.searchUnavailable,
          usage: state.usage
        }
        : state;
    case 'searchStarted':
      return action.requestId !== undefined && isActiveRequest(state, action.requestId) ? withPhase(state, 'searching') : state;
    case 'searchFallback':
      return action.requestId !== undefined && isActiveRequest(state, action.requestId)
        ? preparing(action.requestId, state.retryOf, true)
        : state;
    case 'searchSources':
      return action.requestId !== undefined && action.sources !== undefined && isActiveRequest(state, action.requestId)
        ? {
          phase: 'searching',
          requestId: state.requestId,
          retryOf: state.retryOf,
          text: state.text,
          sources: action.sources,
          searchUnavailable: state.searchUnavailable,
          usage: state.usage
        }
        : state;
    case 'usageReceived':
      return action.requestId !== undefined && action.usage !== undefined && isActiveRequest(state, action.requestId)
        ? {
          phase: state.phase,
          requestId: state.requestId,
          retryOf: state.retryOf,
          text: state.text,
          sources: state.sources,
          searchUnavailable: state.searchUnavailable,
          usage: action.usage
        }
        : state;
    case 'completed':
      return action.requestId !== undefined ? complete(state, action.requestId) : state;
    case 'failed':
      return action.requestId !== undefined ? fail(state, action.requestId, action.error) : state;
    case 'cancelled':
      return action.requestId !== undefined ? cancel(state, action.requestId) : state;
    case 'interrupted':
      return action.requestId !== undefined ? interrupt(state, action.requestId, action.error) : state;
    case 'deliveryChanged':
      return action.requestId !== undefined && action.deliveryState !== undefined && isActiveRequest(state, action.requestId)
        ? withDeliveryState(state, action.deliveryState)
        : state;
    case 'reset':
      return initialRequestState();
    default:
      throw new Error('Unhandled request action: ' + action.kind);
  }
}

function preparing(requestId: string, retryOf?: string, searchUnavailable?: boolean): RequestState {
  return {
    phase: 'preparing',
    requestId: requestId,
    retryOf: retryOf,
    text: '',
    sources: [],
    searchUnavailable: searchUnavailable
  };
}

function withPhase(state: RequestState, phase: RequestPhase): RequestState {
  return {
    phase: phase,
    requestId: state.requestId,
    retryOf: state.retryOf,
    text: state.text,
    sources: state.sources,
    searchUnavailable: state.searchUnavailable,
    usage: state.usage
    ,deliveryState: state.deliveryState
  };
}

function withDeliveryState(state: RequestState, deliveryState: 'connected' | 'recovering' | 'offline'): RequestState {
  return {
    phase: state.phase,
    requestId: state.requestId,
    retryOf: state.retryOf,
    text: state.text,
    sources: state.sources,
    searchUnavailable: state.searchUnavailable,
    usage: state.usage,
    deliveryState: deliveryState
  };
}

function complete(state: RequestState, requestId: string): RequestState {
  if (state.requestId !== requestId) {
    return state;
  }
  switch (state.phase) {
    case 'preparing':
    case 'thinking':
    case 'streaming':
    case 'searching':
      return withPhase(state, 'completed');
    case 'completed':
    case 'failed':
    case 'cancelled':
    case 'interrupted':
    case 'idle':
      return state;
    default:
      return exhaustivePhase(state.phase);
  }
}

function fail(state: RequestState, requestId: string, error: AppError | undefined): RequestState {
  if (!isActiveRequest(state, requestId) || error === undefined) {
    return state;
  }
  return {
    phase: 'failed',
    requestId: state.requestId,
    retryOf: state.retryOf,
    text: state.text,
    sources: state.sources,
    searchUnavailable: state.searchUnavailable,
    usage: state.usage,
    error: error
  };
}

function cancel(state: RequestState, requestId: string): RequestState {
  if (state.requestId !== requestId) {
    return state;
  }
  switch (state.phase) {
    case 'preparing':
    case 'thinking':
    case 'streaming':
    case 'searching':
      return {
        phase: 'cancelled',
        requestId: state.requestId,
        retryOf: state.retryOf,
        text: state.text,
        sources: state.sources,
        searchUnavailable: state.searchUnavailable,
        usage: state.usage
      };
    case 'idle':
    case 'completed':
    case 'failed':
    case 'cancelled':
    case 'interrupted':
      return state;
    default:
      return exhaustivePhase(state.phase);
  }
}

function interrupt(state: RequestState, requestId: string, error: AppError | undefined): RequestState {
  if (!isActiveRequest(state, requestId)) {
    return state;
  }
  return {
    phase: 'interrupted',
    requestId: state.requestId,
    retryOf: state.retryOf,
    text: state.text,
    sources: state.sources,
    searchUnavailable: state.searchUnavailable,
    usage: state.usage,
    error: error
  };
}

function isActiveRequest(state: RequestState, requestId: string): boolean {
  if (state.requestId !== requestId) {
    return false;
  }
  return state.phase === 'preparing'
    || state.phase === 'thinking'
    || state.phase === 'streaming'
    || state.phase === 'searching';
}

function canRetry(phase: RequestPhase): boolean {
  return phase === 'completed' || phase === 'failed' || phase === 'cancelled' || phase === 'interrupted';
}

function exhaustivePhase(phase: never): never {
  throw new Error('Unhandled request phase: ' + phase);
}
