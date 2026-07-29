import { ChatMessage } from '../../domain/chat/ChatEntities';
import { selectLatestTwelveTurns } from '../../domain/chat/ConversationPolicy';
import { AppError, appError } from '../../domain/common/AppError';
import { ModelSelection, supportsReasoningEffort } from '../../domain/model/ModelProfile';
import { normalizeBaseUrl } from '../../domain/url/UrlPolicy';

export const MAX_RESPONSE_IMAGES: number = 4;
export const RESPONSES_TOOL_INCLUDE: string = 'web_search_call.action.sources';

/** Kept outside user content so it cannot be confused with a saved message. */
export const DEFAULT_ASSISTANT_INSTRUCTIONS: string =
  '请默认使用简体中文，语气亲切自然。先直接回答，再补充必要说明；不确定时明确说明。使用联网信息时附上来源。' +
  '如需在回答中展示图片，只能使用标准 Markdown 图片语法 ![简短说明](https://直接图片资源)。该 URL 必须是可直接加载 image/* 的 HTTPS 图片资源。' +
  '不得把新闻、网页、社交帖子、搜索结果页或登录页作为图片 URL；这些内容必须使用普通 Markdown 链接。';

/** Image encoding is supplied by the future media adapter immediately before sending. */
export interface ResponsesImageDataUrl {
  dataUrl: string;
}

export interface ResponsesRequestBuildInput {
  baseUrl: string;
  selection: ModelSelection;
  history: Array<ChatMessage>;
  currentMessage: ChatMessage;
  currentImages: Array<ResponsesImageDataUrl>;
  /** Normal requests always enable search. Compatibility retry may disable it once. */
  webSearchEnabled?: boolean;
}

export interface ResponsesReasoningDto {
  effort: 'medium' | 'high' | 'xhigh';
}

export interface ResponsesInputPartDto {
  type: 'input_text' | 'input_image' | 'output_text';
  text?: string;
  image_url?: string;
  detail?: 'auto';
}

export interface ResponsesInputMessageDto {
  role: 'user' | 'assistant';
  content: Array<ResponsesInputPartDto>;
}

export interface ResponsesWebSearchToolDto {
  type: 'web_search';
}

/** The complete, typed wire body. No credential belongs in this DTO. */
export interface ResponsesRequestDto {
  model: string;
  instructions: string;
  input: Array<ResponsesInputMessageDto>;
  reasoning: ResponsesReasoningDto;
  tools?: Array<ResponsesWebSearchToolDto>;
  tool_choice?: 'auto';
  include?: Array<string>;
  store: boolean;
  stream: boolean;
}

export interface BuiltResponsesRequest {
  url: string;
  body: ResponsesRequestDto;
  bodyText: string;
}

export interface ResponsesRequestBuildResult {
  request?: BuiltResponsesRequest;
  error?: AppError;
}

/**
 * The only owner of Responses request field names. It intentionally maps
 * history to text-only parts; images are allowed only on the current user
 * message and are never retained in any domain entity.
 */
export class ResponsesRequestBuilder {
  build(input: ResponsesRequestBuildInput): ResponsesRequestBuildResult {
    const normalizedBaseUrl = normalizeBaseUrl(input.baseUrl);
    if (!normalizedBaseUrl.valid) {
      return failedBuild('The configured service address is invalid.', 'invalid_base_url');
    }
    if (!isSafeModelId(input.selection.profile.modelId) || !supportsReasoningEffort(input.selection.profile, input.selection.effort)) {
      return failedBuild('The selected model configuration is invalid.', 'invalid_model');
    }
    if (input.currentMessage.role !== 'user') {
      return failedBuild('Only a user message can start a response.', 'invalid_current_message');
    }
    if (input.currentImages.length > MAX_RESPONSE_IMAGES) {
      return failedBuild('A message can contain at most four images.', 'too_many_images');
    }
    if (input.currentImages.length > 0 && !input.selection.profile.supportsVision) {
      return failedBuild('The selected model does not support images.', 'vision_unsupported');
    }
    if (input.currentMessage.text.trim().length === 0 && input.currentImages.length === 0) {
      return failedBuild('Enter a message or add an image before sending.', 'empty_message');
    }

    const currentContent: Array<ResponsesInputPartDto> = [textPart(input.currentMessage.text)];
    for (let index = 0; index < input.currentImages.length; index += 1) {
      const image = input.currentImages[index];
      if (!isSafeImageDataUrl(image.dataUrl)) {
        return failedBuild('One attached image is not ready to send.', 'invalid_image_data');
      }
      currentContent.push({ type: 'input_image', image_url: image.dataUrl, detail: 'auto' });
    }

    const wireInput = historyInput(input.history);
    wireInput.push({ role: 'user', content: currentContent });
    const body: ResponsesRequestDto = {
      model: input.selection.profile.modelId.trim(),
      instructions: DEFAULT_ASSISTANT_INSTRUCTIONS,
      input: wireInput,
      reasoning: { effort: input.selection.effort },
      store: false,
      stream: true
    };
    // This is the only intentionally tool-free shape. The application may
    // request it once after the provider explicitly identifies web_search as
    // unsupported; ordinary calls always carry all three search fields.
    if (input.webSearchEnabled !== false) {
      body.tools = [{ type: 'web_search' }];
      body.tool_choice = 'auto';
      body.include = [RESPONSES_TOOL_INCLUDE];
    }
    return {
      request: {
        url: normalizedBaseUrl.value + '/responses',
        body: body,
        bodyText: JSON.stringify(body)
      }
    };
  }
}

function historyInput(history: Array<ChatMessage>): Array<ResponsesInputMessageDto> {
  const selected = selectLatestTwelveTurns(history);
  const result: Array<ResponsesInputMessageDto> = [];
  for (let index = 0; index < selected.length; index += 1) {
    const message = selected[index];
    result.push({
      role: message.role,
      content: [message.role === 'assistant' ? outputTextPart(message.text) : textPart(message.text)]
    });
  }
  return result;
}

function textPart(text: string): ResponsesInputPartDto {
  return { type: 'input_text', text: text };
}

function outputTextPart(text: string): ResponsesInputPartDto {
  return { type: 'output_text', text: text };
}

function isSafeModelId(value: string): boolean {
  const trimmed = value.trim();
  return trimmed.length > 0 && trimmed.length <= 128 && !/[\s\u0000-\u001f\u007f]/.test(trimmed);
}

function isSafeImageDataUrl(value: string): boolean {
  if (value.length < 32 || value.length > 12 * 1024 * 1024) {
    return false;
  }
  return /^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/.test(value);
}

function failedBuild(message: string, code: string): ResponsesRequestBuildResult {
  return { error: appError('invalidRequest', message, false, code) };
}
