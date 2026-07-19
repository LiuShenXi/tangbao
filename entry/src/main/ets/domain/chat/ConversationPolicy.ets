import { ChatMessage } from './ChatEntities';

export const MAX_CONTEXT_TURNS: number = 12;
export const DEFAULT_SESSION_TITLE_MAX_GRAPHEMES: number = 20;

interface IndexedMessage {
  message: ChatMessage;
  index: number;
}

/**
 * Returns complete user/assistant pairs only. Incomplete, cancelled and failed
 * records are discarded rather than allowing a broken turn into the next API
 * request. Existing `modelKind` values are deliberately returned unchanged:
 * switching models changes only future requests, never historical context.
 */
export function selectRecentConversationTurns(
  messages: Array<ChatMessage>,
  maximumTurns: number = MAX_CONTEXT_TURNS
): Array<ChatMessage> {
  if (maximumTurns <= 0) {
    return [];
  }

  const sorted = stableSortByCreatedAt(messages);
  const completeTurns: Array<Array<ChatMessage>> = [];
  let pendingUser: ChatMessage | undefined = undefined;

  for (let index = 0; index < sorted.length; index += 1) {
    const message = sorted[index];
    if (message.status !== 'completed') {
      // A failed/cancelled assistant closes the user turn it was answering.
      // An incomplete user cannot start history for a later assistant either.
      pendingUser = undefined;
      continue;
    }

    if (message.role === 'user') {
      pendingUser = message;
      continue;
    }

    if (pendingUser !== undefined) {
      completeTurns.push([pendingUser, message]);
      pendingUser = undefined;
    }
  }

  const firstIncludedTurn = completeTurns.length > maximumTurns
    ? completeTurns.length - maximumTurns
    : 0;
  const result: Array<ChatMessage> = [];
  for (let index = firstIncludedTurn; index < completeTurns.length; index += 1) {
    result.push(completeTurns[index][0]);
    result.push(completeTurns[index][1]);
  }
  return result;
}

/** Compatibility-friendly descriptive alias for request builders. */
export function selectLatestTwelveTurns(messages: Array<ChatMessage>): Array<ChatMessage> {
  return selectRecentConversationTurns(messages, MAX_CONTEXT_TURNS);
}

/**
 * Makes a local session title from the first user question. It operates on
 * grapheme clusters rather than UTF-16 code units, so a Chinese character,
 * surrogate-pair emoji, emoji modifier, flag and ZWJ emoji remain intact.
 */
export function titleFromFirstQuestion(
  firstQuestion: string,
  maximumGraphemes: number = DEFAULT_SESSION_TITLE_MAX_GRAPHEMES
): string {
  if (maximumGraphemes <= 0) {
    return '';
  }

  const compactQuestion = firstQuestion.replace(/\s+/g, ' ').trim();
  const graphemes = splitGraphemes(compactQuestion);
  if (graphemes.length <= maximumGraphemes) {
    return compactQuestion;
  }

  let title = '';
  for (let index = 0; index < maximumGraphemes; index += 1) {
    title += graphemes[index];
  }
  return title;
}

export function deriveSessionTitle(firstQuestion: string): string {
  return titleFromFirstQuestion(firstQuestion, DEFAULT_SESSION_TITLE_MAX_GRAPHEMES);
}

function stableSortByCreatedAt(messages: Array<ChatMessage>): Array<ChatMessage> {
  const indexed: Array<IndexedMessage> = [];
  for (let index = 0; index < messages.length; index += 1) {
    indexed.push({ message: messages[index], index: index });
  }
  indexed.sort((left: IndexedMessage, right: IndexedMessage): number => {
    if (left.message.createdAt === right.message.createdAt) {
      return left.index - right.index;
    }
    return left.message.createdAt - right.message.createdAt;
  });

  const sorted: Array<ChatMessage> = [];
  for (let index = 0; index < indexed.length; index += 1) {
    sorted.push(indexed[index].message);
  }
  return sorted;
}

interface CodePointSlice {
  value: number;
  text: string;
  nextIndex: number;
}

function splitGraphemes(value: string): Array<string> {
  const graphemes: Array<string> = [];
  let index = 0;

  while (index < value.length) {
    const first = codePointAt(value, index);
    let grapheme = first.text;
    index = first.nextIndex;
    let regionalIndicators = isRegionalIndicator(first.value) ? 1 : 0;

    while (index < value.length) {
      const next = codePointAt(value, index);
      if (isGraphemeExtend(next.value) || isEmojiModifier(next.value)) {
        grapheme += next.text;
        index = next.nextIndex;
        continue;
      }

      if (isRegionalIndicator(next.value) && regionalIndicators === 1) {
        grapheme += next.text;
        index = next.nextIndex;
        regionalIndicators += 1;
        continue;
      }

      if (next.value === 0x200d) {
        grapheme += next.text;
        index = next.nextIndex;
        if (index < value.length) {
          const joined = codePointAt(value, index);
          grapheme += joined.text;
          index = joined.nextIndex;
        }
        continue;
      }
      break;
    }

    graphemes.push(grapheme);
  }
  return graphemes;
}

function codePointAt(value: string, index: number): CodePointSlice {
  const first = value.charCodeAt(index);
  if (first >= 0xd800 && first <= 0xdbff && index + 1 < value.length) {
    const second = value.charCodeAt(index + 1);
    if (second >= 0xdc00 && second <= 0xdfff) {
      return {
        value: ((first - 0xd800) * 0x400) + second - 0xdc00 + 0x10000,
        text: value.substring(index, index + 2),
        nextIndex: index + 2
      };
    }
  }
  return {
    value: first,
    text: value.substring(index, index + 1),
    nextIndex: index + 1
  };
}

function isGraphemeExtend(value: number): boolean {
  return (value >= 0x0300 && value <= 0x036f)
    || (value >= 0x1ab0 && value <= 0x1aff)
    || (value >= 0x1dc0 && value <= 0x1dff)
    || (value >= 0x20d0 && value <= 0x20ff)
    || (value >= 0xfe00 && value <= 0xfe0f)
    || (value >= 0xfe20 && value <= 0xfe2f)
    || (value >= 0xe0100 && value <= 0xe01ef)
    || value === 0x20e3;
}

function isEmojiModifier(value: number): boolean {
  return value >= 0x1f3fb && value <= 0x1f3ff;
}

function isRegionalIndicator(value: number): boolean {
  return value >= 0x1f1e6 && value <= 0x1f1ff;
}
