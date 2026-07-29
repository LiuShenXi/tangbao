import { util } from '@kit.ArkTS';
import { ChatMessage, ResponseStreamEvent } from '../../../main/ets/domain/chat/ChatEntities';
import { ModelProfile, ModelSelection, SOL_MODEL_PROFILE, TERRA_MODEL_PROFILE } from '../../../main/ets/domain/model/ModelProfile';
import { ApiKeyVaultPort, ResponseStreamObserver } from '../../../main/ets/domain/ports/ChatPorts';
import { ResponsesEventDecoder } from '../../../main/ets/infrastructure/network/ResponsesEventDecoder';
import {
  DEFAULT_ASSISTANT_INSTRUCTIONS,
  ResponsesImageDataUrl,
  ResponsesRequestBuilder,
  ResponsesRequestDto
} from '../../../main/ets/infrastructure/network/ResponsesRequestBuilder';
import {
  HttpStreamStart,
  HttpStreamingGateway,
  HttpStreamingRequest,
  mapHttpStatus,
  mapStreamFailure,
  ResponsesStreamInput,
  ResponsesStreamTransport,
  UnknownResponsesEventReporter
} from '../../../main/ets/infrastructure/network/ResponsesStreamTransport';
import { SseFrame, Utf8SseDecoder } from '../../../main/ets/infrastructure/network/Utf8SseDecoder';

const TEST_BASE_URL: string = 'https://example.test/v1';

export function verifyRequestBuilderUsesBothModelsAllEffortsAndTwelveTurns(): void {
  const builder = new ResponsesRequestBuilder();
  const profiles = [TERRA_MODEL_PROFILE, SOL_MODEL_PROFILE];
  const efforts: Array<'medium' | 'high' | 'xhigh'> = ['medium', 'high', 'xhigh'];
  for (let profileIndex = 0; profileIndex < profiles.length; profileIndex += 1) {
    for (let effortIndex = 0; effortIndex < efforts.length; effortIndex += 1) {
      const result = builder.build({
        baseUrl: TEST_BASE_URL + '/',
        selection: selectionFor(profiles[profileIndex], efforts[effortIndex]),
        history: completeHistory(14),
        currentMessage: message('current', 'user', '今天的天气如何？', 1000),
        currentImages: []
      });
      assertCondition(result.error === undefined && result.request !== undefined, 'A valid selected model must build a request.');
      const built = result.request!;
      assertCondition(built.url === TEST_BASE_URL + '/responses', 'The request URL must be the normalized /responses endpoint.');
      assertCondition(built.body.model === profiles[profileIndex].modelId, 'The selected profile model ID must be used.');
      assertCondition(built.body.reasoning.effort === efforts[effortIndex], 'The selected reasoning effort must be used.');
      assertCondition(built.body.store === false && built.body.stream, 'Streaming requests must be non-stored.');
      assertCondition(
        built.body.instructions === DEFAULT_ASSISTANT_INSTRUCTIONS &&
          built.body.instructions.indexOf('![简短说明](https://直接图片资源)') >= 0 &&
          built.body.instructions.indexOf('普通 Markdown 链接') >= 0,
        'The legacy request builder must retain the same explicit direct-image Markdown instruction as the active relay path.'
      );
      assertCondition(built.body.input.length === 25, 'Only the latest twelve complete text turns plus the current message may be sent.');
      assertCondition(built.body.input[0].content[0].text === 'u3', 'The oldest two turns must be excluded at the request boundary.');
      for (let historyIndex = 0; historyIndex < built.body.input.length - 1; historyIndex += 1) {
        const historical = built.body.input[historyIndex];
        assertCondition(
          historical.content[0].type === (historical.role === 'assistant' ? 'output_text' : 'input_text'),
          'Responses history must encode user text as input_text and assistant text as output_text.'
        );
      }
      assertCondition(
        built.body.input[built.body.input.length - 1].content[0].type === 'input_text',
        'The current user message must remain input_text.'
      );
      assertExactToolFields(built.body);
      assertCondition(built.bodyText.indexOf('fixture-credential') < 0, 'A request body must never contain a credential.');
    }
  }
}

export function verifyRequestBuilderOmitsOnlySearchFieldsForCompatibilityRetry(): void {
  const builder = new ResponsesRequestBuilder();
  const result = builder.build({
    baseUrl: TEST_BASE_URL,
    selection: selectionFor(TERRA_MODEL_PROFILE, 'medium'),
    history: [],
    currentMessage: message('fallback', 'user', 'continue without network', 1),
    currentImages: [],
    webSearchEnabled: false
  });
  assertCondition(result.request !== undefined, 'A compatibility retry must still build a normal Responses request.');
  const body = result.request!.body;
  assertCondition(body.tools === undefined && body.tool_choice === undefined && body.include === undefined, 'Only the compatibility retry may omit all web-search wire fields together.');
}

export function verifyRequestBuilderBuildsZeroToFourCurrentImagesOnly(): void {
  const builder = new ResponsesRequestBuilder();
  for (let count = 0; count <= 4; count += 1) {
    const images: Array<ResponsesImageDataUrl> = [];
    for (let imageIndex = 0; imageIndex < count; imageIndex += 1) {
      images.push({ dataUrl: imageDataUrl(imageIndex) });
    }
    const result = builder.build({
      baseUrl: TEST_BASE_URL,
      selection: selectionFor(TERRA_MODEL_PROFILE, 'medium'),
      history: completeHistory(1),
      currentMessage: message('current-images-' + count.toString(), 'user', '请看图片', 1000),
      currentImages: images
    });
    assertCondition(result.request !== undefined, 'Zero to four current image parts must build.');
    const content = result.request!.body.input[result.request!.body.input.length - 1].content;
    assertCondition(content.length === count + 1, 'The current text and every current image must be represented exactly once.');
    for (let partIndex = 1; partIndex < content.length; partIndex += 1) {
      assertCondition(content[partIndex].type === 'input_image' && content[partIndex].detail === 'auto', 'Every current image must use the input_image/auto wire contract.');
    }
    for (let historyIndex = 0; historyIndex < result.request!.body.input.length - 1; historyIndex += 1) {
      assertCondition(result.request!.body.input[historyIndex].content.length === 1, 'Historical messages must remain text-only.');
    }
  }
  const rejected = builder.build({
    baseUrl: TEST_BASE_URL,
    selection: selectionFor(SOL_MODEL_PROFILE, 'high'),
    history: [],
    currentMessage: message('too-many', 'user', '图片', 1000),
    currentImages: [imageInput(0), imageInput(1), imageInput(2), imageInput(3), imageInput(4)]
  });
  assertCondition(rejected.error !== undefined && rejected.error.code === 'too_many_images', 'A fifth image must be rejected before transport.');
}

export function verifyUtf8SseAllBytePartitionsAndFramingEdges(): void {
  const fixture = 'data:好😀\r\n\r\n';
  const bytes = utf8Bytes(fixture);
  const combinations = 1 << (bytes.length - 1);
  for (let mask = 0; mask < combinations; mask += 1) {
    const decoder = new Utf8SseDecoder();
    const frames: Array<SseFrame> = [];
    let start = 0;
    for (let split = 1; split < bytes.length; split += 1) {
      if ((mask & (1 << (split - 1))) !== 0) {
        appendFrames(frames, decoder.push(byteBuffer(bytes.slice(start, split))));
        start = split;
      }
    }
    appendFrames(frames, decoder.push(byteBuffer(bytes.slice(start))));
    appendFrames(frames, decoder.finish());
    assertCondition(frames.length === 1 && frames[0].data === '好😀', 'Every UTF-8 byte partition must produce the same CJK/emoji SSE frame.');
  }

  const multi = new Utf8SseDecoder();
  const input = ': comment\r\nevent: first\r\ndata: {"one":1}\r\n\r\nevent: second\ndata: {"two":2}\n\ndata: final';
  const multiBytes = utf8Bytes(input);
  const frames: Array<SseFrame> = [];
  appendFrames(frames, multi.push(byteBuffer(multiBytes.slice(0, 12))));
  appendFrames(frames, multi.push(byteBuffer(multiBytes.slice(12, 13))));
  appendFrames(frames, multi.push(byteBuffer(multiBytes.slice(13))));
  appendFrames(frames, multi.finish());
  assertCondition(frames.length === 3, 'Comments, multiple events, CRLF split chunks, LF, and a final no-newline event must frame independently.');
  assertCondition(frames[0].eventName === 'first' && frames[1].eventName === 'second' && frames[2].data === 'final', 'SSE event and data lines must preserve their bounded fields.');
  const done = new Utf8SseDecoder();
  const doneFrames = done.push(byteBuffer(utf8Bytes('data: [DONE]\n\n')));
  assertCondition(doneFrames.length === 1 && doneFrames[0].done, 'The optional DONE sentinel must be recognized by framing only.');
  const invalid = new Utf8SseDecoder();
  invalid.push(byteBuffer(new Uint8Array([100, 97, 116, 97, 58, 0xE4, 0xB8])));
  invalid.finish();
}

export function verifyResponsesDecoderLifecycleReasoningUsageSourcesAndSafety(): void {
  const decoder = new ResponsesEventDecoder('assistant-1');
  assertCondition(decoder.decode('{"type":"response.created"}').events.length === 1, 'Created must start the lifecycle.');
  assertCondition(decoder.decode('{"type":"response.in_progress"}').events.length === 0, 'In-progress must not duplicate started.');
  const delta = decoder.decode('{"type":"response.output_text.delta","delta":"你好"}').events;
  assertCondition(delta.length === 1 && delta[0].kind === 'textDelta' && delta[0].delta === '你好', 'A text delta must be emitted exactly once.');
  const done = decoder.decode('{"type":"response.output_text.done","text":"你好"}');
  assertCondition(done.events.length === 0 && done.outputTextDone === true, 'Output text done must mark a terminal text signal without duplicating streamed text.');
  const finalTextOnly = new ResponsesEventDecoder('assistant-final-text').decode(
    '{"type":"response.output_text.done","text":"完整回答"}'
  );
  assertCondition(
    finalTextOnly.outputTextDone === true && finalTextOnly.events.length === 1 && finalTextOnly.events[0].kind === 'textDelta' &&
      finalTextOnly.events[0].delta === '完整回答',
    'A compatible final-text-only event must preserve its text exactly once.'
  );
  const reasoning = decoder.decode('{"type":"response.output_item.added","item":{"type":"reasoning","summary":"private reasoning"}}').events;
  assertCondition(reasoning.length === 1 && reasoning[0].kind === 'reasoningStarted' && reasoning[0].delta === undefined, 'Reasoning exposes status only and discards reasoning text.');

  const search = decoder.decode('{"type":"response.output_item.done","item":{"type":"web_search_call","action":{"query":"news","sources":[{"url":"https://Example.com/a","title":"Example"},{"url":"https://example.com/a","title":"Duplicate"},{"url":"file:///private","title":"Unsafe"}]}}}').events;
  assertCondition(search.length === 2 && search[0].kind === 'searchStarted' && search[1].kind === 'searchSources', 'A web search call must expose lifecycle and safe sources.');
  assertCondition(search[1].sources !== undefined && search[1].sources.length === 1 && search[1].sources[0].url === 'https://example.com/a', 'Sources must be URL-normalized, deduplicated, and scheme-validated.');
  const openPage = decoder.decode('{"type":"response.web_search_call.in_progress","item":{"type":"web_search_call","action":{"type":"open_page"}}}').events;
  const findPage = decoder.decode('{"type":"response.web_search_call.finding","item":{"type":"web_search_call","action":{"type":"find_in_page"}}}').events;
  assertCondition(openPage.length === 1 && openPage[0].searchAction === 'openPage' && findPage.length === 1 && findPage[0].searchAction === 'findPage', 'Search open-page and find-page events must become typed, user-safe activity states.');
  const citation = decoder.decode('{"type":"response.content_part.done","part":{"type":"output_text","annotations":[{"type":"url_citation","url":"https://example.com/a","title":"Example","start_index":4,"end_index":9},{"type":"url_citation","url":"javascript:alert(1)","title":"Unsafe","start_index":0,"end_index":1}]}}').events;
  assertCondition(citation.length === 1 && citation[0].sources !== undefined && citation[0].sources[0].citationStart === 4, 'URL citations must update the deduplicated safe source with a valid range.');
  const completed = decoder.decode('{"type":"response.completed","response":{"usage":{"input_tokens":-1,"output_tokens":12.8,"total_tokens":-3}}}').events;
  assertCondition(completed.length === 2 && completed[0].kind === 'usage' && completed[0].usage !== undefined, 'Completed must include sanitized usage before its terminal event.');
  assertCondition(completed[0].usage!.inputTokens === 0 && completed[0].usage!.outputTokens === 12 && completed[0].usage!.totalTokens === 0 && completed[1].kind === 'completed', 'Usage values must be clamped and response.completed must be terminal.');
  const malformed = decoder.decode('{not json').events;
  const failed = decoder.decode('{"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded","message":"provider detail must not escape"}}}').events;
  const toolUnsupported = decoder.decode('{"type":"response.failed","error":{"code":"invalid_request_error","param":"tools","message":"web_search is unsupported"}}').events;
  const genericInvalid = decoder.decode('{"type":"response.failed","error":{"code":"invalid_request_error","message":"input is invalid"}}').events;
  const unknown = decoder.decode('{"type":"response.future_event","body":"discarded"}');
  assertCondition(failed.length === 1 && failed[0].error !== undefined && failed[0].error!.kind === 'rateLimited' && failed[0].error!.message.indexOf('provider detail') < 0, 'Failed Responses events must map nested errors without exposing provider detail.');
  assertCondition(toolUnsupported.length === 1 && toolUnsupported[0].error?.kind === 'searchUnsupported' && genericInvalid[0].error?.kind === 'invalidRequest', 'Only explicit web-search incompatibility must receive the searchUnsupported category.');
  assertCondition(malformed.length === 0 && unknown.events.length === 0 && unknown.unknownType === 'response.future_event', 'Malformed JSON and unknown payloads must expose no raw data.');
}

export async function verifyStreamTransportOrderingStatusCancellationAndCloseRules(): Promise<void> {
  const observer = new FixtureObserver();
  const vault = new FixtureVault();
  const gateway = new FixtureGateway();
  const reporter = new FixtureUnknownReporter();
  const transport = new ResponsesStreamTransport(vault, gateway, new ResponsesRequestBuilder(), reporter);
  const cancellation = await transport.stream(streamInput('assistant-stream'), observer);
  await settle();
  const request = gateway.request;
  assertCondition(request !== undefined && request.listenerOrder === 'headers,data,end,request', 'Listeners must be registered before a single stream request starts.');
  request!.emitData(sse('{"type":"response.created"}') );
  request!.emitData(sse('{"type":"response.output_text.delta","delta":"A"}') );
  assertCondition(
    eventKinds(observer.events) === 'started,textDelta' && observer.events[1].delta === 'A',
    'A validated Responses lifecycle must forward the actual incoming delta before a delayed HTTP-status promise settles.'
  );
  request!.emitData(sse('{"type":"response.completed","response":{"usage":{"input_tokens":1,"output_tokens":2,"total_tokens":3}}}') );
  assertCondition(eventKinds(observer.events) === 'started,textDelta', 'Terminal state must remain status-gated while live text stays visible.');
  request!.resolveStatus(200);
  await settle();
  assertCondition(eventKinds(observer.events) === 'started,textDelta,usage,completed', 'A successful delayed status must release only the already-received terminal event without replaying text.');
  assertCondition(
    request!.destroyCount === 1 && request!.startCount === 1 && !request!.usingCache &&
      request!.connectTimeout === 60_000 && request!.readTimeout === 300_000,
    'A request must be single-use, uncached, allow the provider a bounded 60-second first-header window, and be destroyed once.'
  );
  request!.emitData(sse('{"type":"response.output_text.delta","delta":"late"}') );
  assertCondition(eventKinds(observer.events) === 'started,textDelta,usage,completed', 'Late callbacks after completion must be ignored.');
  cancellation.cancel();
  assertCondition(eventKinds(observer.events) === 'started,textDelta,usage,completed', 'Cancelling a completed stream must be inert.');

  const statusObserver = new FixtureObserver();
  const statusGateway = new FixtureGateway();
  const statusTransport = new ResponsesStreamTransport(new FixtureVault(), statusGateway);
  await statusTransport.stream(streamInput('assistant-status'), statusObserver);
  await settle();
  statusGateway.request!.emitData(sse('{"type":"response.output_text.delta","delta":"must not parse"}') );
  assertCondition(statusObserver.events.length === 0, 'An HTTP error body without a validated Responses lifecycle must never release a typed event before its non-2xx status.');
  statusGateway.request!.resolveStatus(401);
  await settle();
  assertCondition(eventKinds(statusObserver.events) === 'failed' && statusObserver.events[0].error!.kind === 'authentication', 'Non-2xx bytes must never be parsed as SSE.');

  const toolFailureObserver = new FixtureObserver();
  const toolFailureGateway = new FixtureGateway();
  const toolFailureTransport = new ResponsesStreamTransport(new FixtureVault(), toolFailureGateway);
  await toolFailureTransport.stream(streamInput('assistant-tool-error'), toolFailureObserver);
  await settle();
  toolFailureGateway.request!.emitData(byteBuffer(utf8Bytes('{"error":{"code":"invalid_request_error","param":"tools","message":"web_search unsupported"}}')));
  toolFailureGateway.request!.resolveStatus(400);
  await settle();
  assertCondition(toolFailureObserver.events.length === 1 && toolFailureObserver.events[0].error?.kind === 'searchUnsupported', 'A bounded HTTP error body may classify only an explicit web-search incompatibility for the fallback policy.');

  const cancelObserver = new FixtureObserver();
  const cancelGateway = new FixtureGateway();
  const cancelTransport = new ResponsesStreamTransport(new FixtureVault(), cancelGateway);
  const cancel = await cancelTransport.stream(streamInput('assistant-cancel'), cancelObserver);
  await settle();
  cancel.cancel();
  cancel.cancel();
  cancelGateway.request!.emitData(sse('{"type":"response.output_text.delta","delta":"late"}') );
  cancelGateway.request!.resolveStatus(200);
  cancelGateway.request!.emitEnd();
  assertCondition(eventKinds(cancelObserver.events) === 'cancelled' && cancelGateway.request!.destroyCount === 1, 'Cancellation must be idempotent, use the cancelled action, and ignore late callbacks.');

  const closeObserver = new FixtureObserver();
  const closeGateway = new FixtureGateway();
  const closeTransport = new ResponsesStreamTransport(new FixtureVault(), closeGateway);
  await closeTransport.stream(streamInput('assistant-close'), closeObserver);
  await settle();
  closeGateway.request!.resolveStatus(200);
  closeGateway.request!.emitData(sse('{"type":"response.created"}') );
  closeGateway.request!.emitEnd();
  await settle();
  assertCondition(eventKinds(closeObserver.events) === 'started,failed' && closeObserver.events[1].error!.kind === 'interrupted', 'A close before response.completed must become interrupted, not completed.');

  const endedBeforeStatusObserver = new FixtureObserver();
  const endedBeforeStatusGateway = new FixtureGateway();
  const endedBeforeStatusTransport = new ResponsesStreamTransport(new FixtureVault(), endedBeforeStatusGateway);
  await endedBeforeStatusTransport.stream(streamInput('assistant-end-before-status'), endedBeforeStatusObserver);
  await settle();
  endedBeforeStatusGateway.request!.emitData(sse('{"type":"response.created"}'));
  endedBeforeStatusGateway.request!.emitData(sse('{"type":"response.output_text.delta","delta":"before-end"}'));
  endedBeforeStatusGateway.request!.emitEnd();
  endedBeforeStatusGateway.request!.emitData(sse('{"type":"response.output_text.delta","delta":"late-after-end"}'));
  endedBeforeStatusGateway.request!.resolveStatus(200);
  await settle();
  assertCondition(
    eventKinds(endedBeforeStatusObserver.events) === 'started,textDelta,failed'
      && endedBeforeStatusObserver.events[1].delta === 'before-end'
      && endedBeforeStatusObserver.events[2].error!.kind === 'interrupted'
      && endedBeforeStatusGateway.request!.destroyCount === 1,
    'Data received after dataEnd must be ignored even while the HTTP status is pending.'
  );

  const doneObserver = new FixtureObserver();
  const doneGateway = new FixtureGateway();
  const doneTransport = new ResponsesStreamTransport(new FixtureVault(), doneGateway);
  await doneTransport.stream(streamInput('assistant-done'), doneObserver);
  await settle();
  doneGateway.request!.resolveStatus(200);
  doneGateway.request!.emitData(sse('[DONE]'));
  doneGateway.request!.emitEnd();
  await settle();
  assertCondition(
    eventKinds(doneObserver.events) === 'failed' && doneObserver.events[0].error!.kind === 'interrupted',
    'The optional DONE marker must not replace the authoritative response.completed event.'
  );

  const reporterObserver = new FixtureObserver();
  const reporterGateway = new FixtureGateway();
  const reporterTransport = new ResponsesStreamTransport(
    new FixtureVault(), reporterGateway, new ResponsesRequestBuilder(), new ThrowingUnknownReporter()
  );
  await reporterTransport.stream(streamInput('assistant-unknown-reporter'), reporterObserver);
  await settle();
  reporterGateway.request!.resolveStatus(200);
  reporterGateway.request!.emitData(sse('{"type":"response.future_event","discard":"never retained"}'));
  reporterGateway.request!.emitData(sse('{"type":"response.completed"}'));
  await settle();
  assertCondition(
    eventKinds(reporterObserver.events) === 'completed' && reporterGateway.request!.destroyCount === 1,
    'An optional unknown-event reporter must not make an otherwise valid stream fail.'
  );
  assertCondition(reporter.types.length === 0, 'Known events must not report unknown payload values.');
}

export async function verifyStreamTransportHandlesPreStatusBurstsAndFinalTextCompletion(): Promise<void> {
  const observer = new FixtureObserver();
  const gateway = new FixtureGateway();
  const transport = new ResponsesStreamTransport(new FixtureVault(), gateway);
  await transport.stream(streamInput('assistant-pre-status-burst'), observer);
  await settle();

  const request = gateway.request;
  assertCondition(request !== undefined, 'A pre-status burst test requires a started stream request.');
  request!.emitData(sse('{"type":"response.created"}'));
  for (let index = 0; index < 17; index += 1) {
    request!.emitData(sse('{"type":"response.output_text.delta","delta":"' + index.toString() + '"}'));
  }
  assertCondition(
    observer.events.length === 18 && observer.events[0].kind === 'started' && observer.events[1].kind === 'textDelta' &&
      observer.events[1].delta === '0' && observer.events[17].delta === '16',
    'A long real SSE burst must reveal each received delta before the delayed status and data-end terminal signals.'
  );
  request!.emitData(sse('{"type":"response.output_text.done","text":"012345678910111213141516"}'));
  request!.emitEnd();
  request!.resolveStatus(200);
  await settle();

  let deltaCount = 0;
  for (let index = 0; index < observer.events.length; index += 1) {
    if (observer.events[index].kind === 'textDelta') {
      deltaCount += 1;
    }
  }
  assertCondition(
    deltaCount === 17 && observer.events.length === 19 && observer.events[18].kind === 'completed' && request!.destroyCount === 1,
    'More than sixteen pre-status chunks must stream incrementally and complete after a clean final text signal.'
  );
}

/** A compatibility stream may omit response.created, but framed pre-status text must never be decoded twice. */
export async function verifyStreamTransportDoesNotReplayNoLifecycleCompatibilityFrames(): Promise<void> {
  const observer = new FixtureObserver();
  const gateway = new FixtureGateway();
  const transport = new ResponsesStreamTransport(new FixtureVault(), gateway);
  await transport.stream(streamInput('assistant-no-lifecycle'), observer);
  await settle();

  gateway.request!.emitData(sse('{"type":"response.output_text.delta","delta":"once"}'));
  gateway.request!.emitData(sse('{"type":"response.output_text.done","text":"once"}'));
  gateway.request!.emitEnd();
  assertCondition(observer.events.length === 0, 'A stream without a lifecycle frame must keep its typed events status-gated.');
  gateway.request!.resolveStatus(200);
  await settle();

  assertCondition(
    eventKinds(observer.events) === 'textDelta,completed' && observer.events[0].delta === 'once' && gateway.request!.destroyCount === 1,
    'A successful no-lifecycle compatibility stream must release its one real delta exactly once, then complete without replaying framed bytes.'
  );
}

export function verifySafeHttpAndNetworkErrorMapping(): void {
  assertCondition(mapHttpStatus(429).kind === 'rateLimited' && mapHttpStatus(503).kind === 'networkUnavailable', 'HTTP status mapping must be safe and actionable.');
  assertCondition(
    mapHttpStatus(422).kind === 'invalidRequest' && mapHttpStatus(401).kind === 'authentication' &&
      mapHttpStatus(413).kind === 'invalidRequest' && mapHttpStatus(413).code === 'http_413',
    'HTTP client failures, including oversized image requests, must retain only safe actionable categories.'
  );
  assertCondition(mapHttpStatus(418).kind === 'unknown', 'Unclassified HTTP statuses must not be falsely presented as local connectivity failures.');
  assertCondition(mapStreamFailure(new FixtureCodedError(2300028)).kind === 'timeout', 'NetworkKit timeout codes must map to timeout.');
  assertCondition(mapStreamFailure(new FixtureCodedError(2300094)).kind === 'authentication', 'NetworkKit authentication codes must map to authentication.');
  assertCondition(mapStreamFailure(new FixtureCodedError(2300007)).kind === 'networkUnavailable', 'NetworkKit connectivity codes must map to a recoverable network failure.');
  assertCondition(mapStreamFailure(new FixturePlainNumericCode(2300052)).code === 'server_no_response', 'A server that returns no headers or data must retain its own safe diagnostic category.');
  assertCondition(
    mapStreamFailure(new FixturePlainNumericCode(2300063)).kind === 'invalidRequest' &&
      mapStreamFailure(new FixturePlainStringCode('2300063')).code === 'request_body_too_large',
    'Plain BusinessError objects and numeric-string codes must preserve the native maximum-size category.'
  );
  assertCondition(mapStreamFailure(new Error('fixture unknown')).kind === 'unknown', 'Unknown request-start failures must not be mislabeled as network outages.');
}

function assertExactToolFields(body: ResponsesRequestDto): void {
  const tools = body.tools;
  const choice = body.tool_choice;
  const include = body.include;
  assertCondition(tools !== undefined && tools.length === 1 && tools[0].type === 'web_search' && choice === 'auto' && include !== undefined && include[0] === 'web_search_call.action.sources', 'The Responses web-search fields must exactly match the contract.');
}

function selectionFor(profile: ModelProfile, effort: 'medium' | 'high' | 'xhigh'): ModelSelection {
  return { profile: profile, effort: effort };
}

function completeHistory(turnCount: number): Array<ChatMessage> {
  const result: Array<ChatMessage> = [];
  for (let turn = 1; turn <= turnCount; turn += 1) {
    result.push(message('u-' + turn.toString(), 'user', 'u' + turn.toString(), turn * 10));
    result.push(message('a-' + turn.toString(), 'assistant', 'a' + turn.toString(), turn * 10 + 1));
  }
  return result;
}

function message(id: string, role: 'user' | 'assistant', text: string, createdAt: number): ChatMessage {
  return { id: id, sessionId: 'session-1', role: role, text: text, status: 'completed', createdAt: createdAt, updatedAt: createdAt };
}

function imageInput(index: number): ResponsesImageDataUrl {
  return { dataUrl: imageDataUrl(index) };
}

function imageDataUrl(index: number): string {
  return 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAA' + index.toString() + 'A';
}

function utf8Bytes(value: string): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(value);
}

function byteBuffer(bytes: Uint8Array): ArrayBuffer {
  const result = new ArrayBuffer(bytes.length);
  const target = new Uint8Array(result);
  for (let index = 0; index < bytes.length; index += 1) {
    target[index] = bytes[index];
  }
  return result;
}

function appendFrames(target: Array<SseFrame>, frames: Array<SseFrame>): void {
  for (let index = 0; index < frames.length; index += 1) {
    target.push(frames[index]);
  }
}

function sse(data: string): ArrayBuffer {
  return byteBuffer(utf8Bytes('data: ' + data + '\n\n'));
}

function streamInput(assistantMessageId: string): ResponsesStreamInput {
  return {
    baseUrl: TEST_BASE_URL,
    selection: selectionFor(TERRA_MODEL_PROFILE, 'medium'),
    history: [],
    currentMessage: message('current-stream', 'user', 'hello', 1),
    currentImages: [],
    assistantMessageId: assistantMessageId
  };
}

async function settle(): Promise<void> {
  await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
}

function eventKinds(events: Array<ResponseStreamEvent>): string {
  let value = '';
  for (let index = 0; index < events.length; index += 1) {
    value += index === 0 ? events[index].kind : ',' + events[index].kind;
  }
  return value;
}

class FixtureObserver implements ResponseStreamObserver {
  readonly events: Array<ResponseStreamEvent> = [];

  onEvent(event: ResponseStreamEvent): void {
    this.events.push(event);
  }
}

class FixtureUnknownReporter implements UnknownResponsesEventReporter {
  readonly types: Array<string> = [];

  onUnknownEventType(type: string): void {
    this.types.push(type);
  }
}

class ThrowingUnknownReporter implements UnknownResponsesEventReporter {
  onUnknownEventType(_type: string): void {
    throw new Error('fixture reporter failure');
  }
}

class FixtureVault implements ApiKeyVaultPort {
  async has(_modelKind: 'terra' | 'sol'): Promise<boolean> { return true; }
  async set(_modelKind: 'terra' | 'sol', _keyValue: string): Promise<void> {}
  async remove(_modelKind: 'terra' | 'sol'): Promise<void> {}
  async getForRequest(_modelKind: 'terra' | 'sol'): Promise<string | undefined> { return 'fixture-credential'; }
}

class FixtureGateway implements HttpStreamingGateway {
  request: FixtureHttpRequest | undefined = undefined;

  create(): HttpStreamingRequest {
    this.request = new FixtureHttpRequest();
    return this.request;
  }
}

class FixtureHttpRequest implements HttpStreamingRequest {
  private headersListener: (() => void) | undefined = undefined;
  private dataListener: ((chunk: ArrayBuffer) => void) | undefined = undefined;
  private endListener: (() => void) | undefined = undefined;
  private resolveStatusPromise: ((status: number) => void) | undefined = undefined;
  listenerOrder: string = '';
  startCount: number = 0;
  destroyCount: number = 0;
  usingCache: boolean = true;
  connectTimeout: number = 0;
  readTimeout: number = 0;

  onHeadersReceive(listener: () => void): void {
    this.headersListener = listener;
    this.listenerOrder = this.listenerOrder.length === 0 ? 'headers' : this.listenerOrder + ',headers';
  }

  onDataReceive(listener: (chunk: ArrayBuffer) => void): void {
    this.dataListener = listener;
    this.listenerOrder += ',data';
  }

  onDataEnd(listener: () => void): void {
    this.endListener = listener;
    this.listenerOrder += ',end';
  }

  async requestInStream(start: HttpStreamStart): Promise<number> {
    this.startCount += 1;
    this.listenerOrder += ',request';
    this.usingCache = start.usingCache;
    this.connectTimeout = start.connectTimeoutMs;
    this.readTimeout = start.readTimeoutMs;
    return await new Promise<number>((resolve: (status: number) => void): void => {
      this.resolveStatusPromise = resolve;
    });
  }

  destroy(): void {
    this.destroyCount += 1;
  }

  resolveStatus(status: number): void {
    if (this.resolveStatusPromise !== undefined) {
      this.resolveStatusPromise(status);
    }
  }

  emitData(chunk: ArrayBuffer): void {
    if (this.dataListener !== undefined) {
      this.dataListener(chunk);
    }
  }

  emitEnd(): void {
    if (this.endListener !== undefined) {
      this.endListener();
    }
  }
}

class FixtureCodedError extends Error {
  readonly code: number;

  constructor(code: number) {
    super('fixture-only');
    this.code = code;
  }
}

class FixturePlainNumericCode {
  readonly code: number;

  constructor(code: number) {
    this.code = code;
  }
}

class FixturePlainStringCode {
  readonly code: string;

  constructor(code: string) {
    this.code = code;
  }
}

function assertCondition(condition: boolean, message: string): void {
  if (!condition) {
    throw new Error(message);
  }
}

export interface StreamingContractCase {
  name: string;
  verify: () => void | Promise<void>;
}

export const STREAMING_CONTRACT_CASES: Array<StreamingContractCase> = [
  { name: 'builds exact Responses requests for both models and all efforts', verify: verifyRequestBuilderUsesBothModelsAllEffortsAndTwelveTurns },
  { name: 'omits search fields only for a compatibility retry', verify: verifyRequestBuilderOmitsOnlySearchFieldsForCompatibilityRetry },
  { name: 'builds zero to four current input images and excludes historical images', verify: verifyRequestBuilderBuildsZeroToFourCurrentImagesOnly },
  { name: 'frames every UTF-8 chunk partition plus SSE line boundaries', verify: verifyUtf8SseAllBytePartitionsAndFramingEdges },
  { name: 'decodes lifecycle, reasoning, usage, web sources, citations, and malformed payloads safely', verify: verifyResponsesDecoderLifecycleReasoningUsageSourcesAndSafety },
  { name: 'orders streaming transport listeners, status, cancellation, and close handling', verify: verifyStreamTransportOrderingStatusCancellationAndCloseRules },
  { name: 'handles a realistic pre-status SSE burst and final-text completion', verify: verifyStreamTransportHandlesPreStatusBurstsAndFinalTextCompletion },
  { name: 'does not replay successful no-lifecycle compatibility frames', verify: verifyStreamTransportDoesNotReplayNoLifecycleCompatibilityFrames },
  { name: 'maps HTTP and NetworkKit failures without provider bodies', verify: verifySafeHttpAndNetworkErrorMapping }
];
