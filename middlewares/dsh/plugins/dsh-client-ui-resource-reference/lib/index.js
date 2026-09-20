/**
 * @muse/dsh-client-ui-resource-reference — host half.
 *
 * Records what the model saw. The browser half turns a pasted Host reference
 * into a composer chip whose model projection is
 * `<muse-resource-reference>{…json…}</muse-resource-reference>`, so the exact
 * reference metadata already travels inside the logged `user/message` text.
 * This half derives the structured `muse/resource-reference` session event from
 * that same text: one event per reference block, appended right after the
 * message that carries it, so a log reader can reconstruct the references
 * without re-parsing the prompt, and the projection can never disagree with the
 * message it came from.
 *
 * The event is log-only: it is not a Surface event, does not enter the model
 * request fold, and does not change `request/header` or `request/context`.
 *
 * The plugin exists as a mounted row only because the DSH client module graph
 * scans mounted rows for the `dsh.client` manifest; the row needs no service.
 *
 * Format authority: `README.md` in this package. `lib/client.js` emits the
 * block this file parses; keep the two in step.
 */

/** Cordis plugin name. */
export const name = '@muse/dsh-client-ui-resource-reference';

/** Protocol tag of the payload JSON. */
const PROTOCOL = 'muse.clipboard/resource-reference/v1';

/** Model-visible block delimiters emitted by the client half's codec. */
const BLOCK_PATTERN = /<muse-resource-reference>\s*([\s\S]*?)\s*<\/muse-resource-reference>/gu;

/** Excerpt bound in UTF-8 bytes (Q-4), re-applied on the way into the log. */
const EXCERPT_MAX_BYTES = 8192;
const DISPLAY_NAME_MAX_CHARS = 160;
const OPAQUE_REF = /^[A-Za-z0-9._~-]{1,128}$/;

const encoder = new TextEncoder();

/**
 * UTF-8 byte length of one string.
 * @param {string} text - the text.
 * @returns {number} byte length.
 */
function utf8Bytes(text) {
  return encoder.encode(text).length;
}

/**
 * Bound text to a UTF-8 byte budget without splitting a code point.
 * @param {string} text - source text.
 * @param {number} maxBytes - byte budget.
 * @returns {{ text: string, bytes: number, truncated: boolean }} the bounded excerpt.
 */
function boundExcerpt(text, maxBytes) {
  let bytes = 0;
  let end = 0;
  for (const character of text) {
    const width = utf8Bytes(character);
    if (bytes + width > maxBytes) {
      return { text: text.slice(0, end), bytes, truncated: true };
    }
    bytes += width;
    end += character.length;
  }
  return { text, bytes, truncated: false };
}

/**
 * Validate one reference block payload before it enters the session log.
 * @param {unknown} value - parsed block JSON.
 * @returns {object | undefined} the event payload, or undefined when unusable.
 */
function eventPayload(value) {
  if (typeof value !== 'object' || value === null) return undefined;
  if (value.protocol !== PROTOCOL) return undefined;
  if (typeof value.resourceRef !== 'string' || !OPAQUE_REF.test(value.resourceRef)) return undefined;
  if (typeof value.displayName !== 'string' || value.displayName.trim() === '') return undefined;
  if (typeof value.excerpt !== 'string') return undefined;
  const excerpt = boundExcerpt(value.excerpt, EXCERPT_MAX_BYTES);
  return {
    protocol: PROTOCOL,
    source: typeof value.source === 'string' ? value.source : 'host.selection',
    resourceRef: value.resourceRef,
    ...(typeof value.viewRef === 'string' && OPAQUE_REF.test(value.viewRef)
      ? { viewRef: value.viewRef }
      : {}),
    ...(typeof value.mountRef === 'string' && value.mountRef.trim() !== ''
      ? { mountRef: value.mountRef }
      : {}),
    displayName: value.displayName.trim().slice(0, DISPLAY_NAME_MAX_CHARS),
    ...(typeof value.anchor === 'object' && value.anchor !== null ? { anchor: value.anchor } : {}),
    excerpt: excerpt.text,
    excerptBytes: excerpt.bytes,
    truncated: value.truncated === true || excerpt.truncated,
    capturedAt: Number.isSafeInteger(value.capturedAt) ? value.capturedAt : 0,
  };
}

/**
 * Every model-visible text block of a user message event.
 * @param {object} data - the `user/message` event data.
 * @returns {string} the concatenated text.
 */
function messageText(data) {
  if (typeof data !== 'object' || data === null) return '';
  const content = data.content;
  if (!Array.isArray(content)) return '';
  const parts = [];
  for (const block of content) {
    if (typeof block !== 'object' || block === null) continue;
    if (block.type !== 'text' || typeof block.text !== 'string') continue;
    parts.push(block.text);
  }
  return parts.join('\n');
}

/**
 * Reference payloads carried by one model-visible text.
 * @param {string} text - the message text.
 * @returns {readonly object[]} validated payloads in document order.
 */
function referencePayloads(text) {
  const payloads = [];
  for (const match of text.matchAll(BLOCK_PATTERN)) {
    let parsed;
    try {
      parsed = JSON.parse(match[1]);
    } catch {
      continue;
    }
    const payload = eventPayload(parsed);
    if (payload !== undefined) payloads.push(payload);
  }
  return payloads;
}

/**
 * Whether the reference of one source message is already in the log.
 *
 * Appending is deferred by a microtask, so a session replayed through the same
 * observer must not record the same reference twice.
 * @param {object} session - the session.
 * @param {number} seq - seq of the `user/message` event the reference came from.
 * @returns {boolean} whether an event for that message already exists.
 */
function alreadyRecorded(session, seq) {
  return session.events.some(
    event => event.type === 'muse/resource-reference' && event.data?.sourceSeq === seq,
  );
}

/**
 * Record the references of one appended user message.
 *
 * The append is deferred to a microtask: `session/event` observers run inside
 * the appending transaction, and `Session.append` refuses to reenter it. One
 * message's references are checked and recorded as a unit, so the first append
 * of a multi-reference message does not hide the rest of them.
 * @param {object} session - the session that grew.
 * @param {object} event - the appended event.
 * @param {readonly object[]} payloads - validated payloads of that message.
 */
function recordLater(session, event, payloads) {
  queueMicrotask(() => {
    if (alreadyRecorded(session, event.seq)) return;
    for (const payload of payloads) {
      try {
        session.append('muse/resource-reference', { ...payload, sourceSeq: event.seq });
      } catch (error) {
        // The reference is informational: the model-visible block is already in
        // the logged user message, so a rejected append loses nothing the model
        // saw. Nothing else can reach this catch — the append is the one call.
        console.warn('[muse-resource-reference] reference event rejected:', error);
      }
    }
  });
}

/**
 * Subscribe to the session append feed and project reference blocks.
 * @param ctx - host context.
 */
export function apply(ctx) {
  ctx.effect(
    () => ctx.on('session/event', (session, event) => {
      if (event === null || typeof event !== 'object') return;
      if (event.type !== 'user/message') return;
      const payloads = referencePayloads(messageText(event.data));
      if (payloads.length === 0) return;
      recordLater(session, event, payloads);
    }),
    'muse-resource-reference: session event projection',
  );
}
