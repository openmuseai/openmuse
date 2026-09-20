/*!
 * @muse/dsh-client-ui-resource-reference — client half.
 *
 * Recognises the Muse Host resource-reference payload on paste into the DSH
 * composer and hands the composer a structured reference: the composer inserts
 * a reference chip instead of the raw text, the chip stays editable and
 * removable, and the message carries a model-visible block naming the source
 * (RCX-01..RCX-04).
 *
 * The payload is written by the OpenMuse Host editor on copy:
 *
 *   - `text/plain`  the selected text (external-app fallback, untouched);
 *   - `text/html`   the copied fragment, prefixed by
 *                   `<div data-muse-resource-reference="<base64url json>" …>`;
 *   - `io.openmuse.MuseResourceReference`
 *                   the same JSON as a custom platform format (Host-to-Host).
 *
 * A browser `paste` event can only see `text/plain` and `text/html`, so this
 * half reads the marker inside the HTML item. It claims a paste only when that
 * marker is present and decodes to a valid payload: every other paste keeps the
 * composer's existing behavior (plain text, image intake).
 *
 * Registration: one `InputTriggerSource` on `ctx.inputTriggers` named
 * `muse-resource-reference`. A registered source is what makes the reference
 * sendable — the trigger pipeline resolves this source's `codec` when the user
 * submits, so the chip's `ref` becomes the model block below. Its `paste` hook
 * is the decoder the composer's paste path consults.
 *
 * The payload carries opaque references only (`resourceRef`/`viewRef`/
 * `mountRef`), a bounded display name, a block-range anchor, and an excerpt
 * bounded to 8192 UTF-8 bytes with an explicit `truncated` flag. No device path
 * ever crosses this boundary.
 *
 * Format authority: `README.md` in this package. `lib/index.js` (host half)
 * parses the model block emitted by `serialize` and records it as the
 * `muse/resource-reference` session event; keep the two in step.
 */
window.__ModuleLoader__.load({
  id: '@muse/dsh-client-ui-resource-reference',
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;

    const TRIGGER = '@';
    const SOURCE_NAME = 'muse-resource-reference';
    const PROTOCOL = 'muse.clipboard/resource-reference/v1';

    /** Attribute carrying the base64url payload inside the copied HTML. */
    const HTML_ATTRIBUTE = 'data-muse-resource-reference';
    /** Model-visible block delimiters; `lib/index.js` parses these. */
    const BLOCK_OPEN = '<muse-resource-reference>';
    const BLOCK_CLOSE = '</muse-resource-reference>';

    /** Excerpt bound in UTF-8 bytes (Q-4). */
    const EXCERPT_MAX_BYTES = 8192;
    const DISPLAY_NAME_MAX_CHARS = 160;
    const LABEL_MAX_CHARS = 200;
    const ANCHOR_LABEL_MAX_CHARS = 64;
    /** Opaque reference grammar shared with the DSH opening/resolve contracts. */
    const OPAQUE_REF = /^[A-Za-z0-9._~-]{1,128}$/;
    const HTML_MARKER = new RegExp(`${HTML_ATTRIBUTE}="([A-Za-z0-9_=+/-]+)"`);

    const decoder = new TextDecoder();
    const encoder = new TextEncoder();

    /**
     * Decode one base64url string to UTF-8 text.
     * @param {string} value - base64url text.
     * @returns {string | undefined} decoded text, or undefined when malformed.
     */
    function decodeBase64Url(value) {
      const normalised = value.replace(/-/gu, '+').replace(/_/gu, '/');
      const padded = normalised + '='.repeat((4 - (normalised.length % 4)) % 4);
      try {
        const binary = atob(padded);
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index += 1) {
          bytes[index] = binary.charCodeAt(index);
        }
        return decoder.decode(bytes);
      } catch {
        return undefined;
      }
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
        const width = encoder.encode(character).length;
        if (bytes + width > maxBytes) {
          return { text: text.slice(0, end), bytes, truncated: true };
        }
        bytes += width;
        end += character.length;
      }
      return { text, bytes, truncated: false };
    }

    /**
     * Clamp a display string to a character budget.
     * @param {unknown} value - candidate.
     * @param {number} maxChars - character budget.
     * @returns {string | undefined} the clamped string, or undefined when absent/empty.
     */
    function boundedString(value, maxChars) {
      if (typeof value !== 'string') return undefined;
      const trimmed = value.trim();
      if (trimmed === '') return undefined;
      return trimmed.length <= maxChars ? trimmed : trimmed.slice(0, maxChars);
    }

    /**
     * Validate and re-bound one decoded anchor.
     * @param {unknown} value - anchor from the payload.
     * @returns {object | undefined} the canonical anchor.
     */
    function normalizeAnchor(value) {
      if (typeof value !== 'object' || value === null) return undefined;
      const start = value.startBlock;
      const end = value.endBlock;
      if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end)) return undefined;
      if (start < 0 || end < start) return undefined;
      const label = boundedString(value.label, ANCHOR_LABEL_MAX_CHARS);
      return {
        kind: typeof value.kind === 'string' ? value.kind : 'range',
        startBlock: start,
        endBlock: end,
        ...(boundedString(value.startBlockRef, 128) === undefined
          ? {}
          : { startBlockRef: boundedString(value.startBlockRef, 128) }),
        ...(boundedString(value.endBlockRef, 128) === undefined
          ? {}
          : { endBlockRef: boundedString(value.endBlockRef, 128) }),
        label: label === undefined ? `blocks ${start + 1}–${end + 1}` : label,
      };
    }

    /**
     * Validate one decoded payload and re-apply every bound.
     *
     * The clipboard is a wire boundary: a foreign or hand-edited payload must
     * not be able to inject an unbounded excerpt, a non-opaque reference, or an
     * unknown shape into the composer or the model request.
     * @param {unknown} value - parsed payload JSON.
     * @returns {object | undefined} the canonical payload.
     */
    function normalizePayload(value) {
      if (typeof value !== 'object' || value === null) return undefined;
      if (value.protocol !== PROTOCOL) return undefined;
      const resourceRef = value.resourceRef;
      if (typeof resourceRef !== 'string' || !OPAQUE_REF.test(resourceRef)) return undefined;
      const viewRef = value.viewRef;
      if (viewRef !== undefined && (typeof viewRef !== 'string' || !OPAQUE_REF.test(viewRef))) {
        return undefined;
      }
      const mountRef = boundedString(value.mountRef, 256);
      const displayName = boundedString(value.displayName, DISPLAY_NAME_MAX_CHARS);
      if (displayName === undefined) return undefined;
      const anchor = normalizeAnchor(value.anchor);
      if (anchor === undefined) return undefined;
      if (typeof value.excerpt !== 'string') return undefined;
      const excerpt = boundExcerpt(value.excerpt, EXCERPT_MAX_BYTES);
      return {
        protocol: PROTOCOL,
        source: typeof value.source === 'string' ? value.source : 'host.selection',
        resourceRef,
        ...(viewRef === undefined ? {} : { viewRef }),
        ...(mountRef === undefined ? {} : { mountRef }),
        displayName,
        anchor,
        excerpt: excerpt.text,
        excerptBytes: excerpt.bytes,
        truncated: value.truncated === true || excerpt.truncated,
        capturedAt: Number.isSafeInteger(value.capturedAt) ? value.capturedAt : 0,
      };
    }

    /**
     * Read the payload out of one copied HTML fragment.
     * @param {string} html - `text/html` clipboard item.
     * @returns {object | undefined} the canonical payload.
     */
    function payloadFromHtml(html) {
      const match = HTML_MARKER.exec(html);
      if (match === null) return undefined;
      const json = decodeBase64Url(match[1]);
      if (json === undefined) return undefined;
      try {
        return normalizePayload(JSON.parse(json));
      } catch {
        return undefined;
      }
    }

    /**
     * Chip label of one payload: source name plus anchor.
     * @param {object} payload - canonical payload.
     * @returns {string} the label.
     */
    function labelOf(payload) {
      const label = `${payload.displayName} · ${payload.anchor.label}`;
      return label.length <= LABEL_MAX_CHARS ? label : label.slice(0, LABEL_MAX_CHARS);
    }

    /** JSON of one payload with the field order the model block pins. */
    function payloadJson(payload) {
      return JSON.stringify(payload);
    }

    /**
     * Model-visible projection of one reference.
     *
     * `<` is written as its JSON escape so neither delimiter can appear
     * literally inside the payload: a copied excerpt that contains
     * `</muse-resource-reference>` is data, not the end of the block, and an
     * editor that never closes the block cannot swallow the rest of a message.
     * @param {object} payload - canonical payload.
     * @returns {string} the block the model reads.
     */
    function modelBlock(payload) {
      return `${BLOCK_OPEN}\n${payloadJson(payload).replace(/</gu, '\\u003c')}\n${BLOCK_CLOSE}`;
    }

    /**
     * Turn one pasted clipboard payload into a reference insertion.
     * @param {{ text: string, html: string }} clipboard - pasted items.
     * @returns {object | undefined} the insertion, or undefined when this source claims nothing.
     */
    function paste(clipboard) {
      if (typeof clipboard !== 'object' || clipboard === null) return undefined;
      if (typeof clipboard.html !== 'string' || clipboard.html === '') return undefined;
      const payload = payloadFromHtml(clipboard.html);
      if (payload === undefined) return undefined;
      return {
        source: SOURCE_NAME,
        ref: payloadJson(payload),
        label: labelOf(payload),
        appearance: 'file',
        clipboardText: labelOf(payload),
      };
    }

    /**
     * Read one chip `ref` back into its canonical payload.
     * @param {string} ref - the chip's stored reference.
     * @returns {Promise<object>} the payload, rejected when the ref is unreadable.
     */
    function readRef(ref) {
      // A ref that does not read back must fail the send loudly: the pipeline
      // would otherwise fall back to the chip's clipboard text and quietly send
      // a reference the model cannot follow.
      try {
        const payload = normalizePayload(JSON.parse(ref));
        if (payload === undefined) {
          return Promise.reject(new Error('muse-resource-reference: reference payload is not readable'));
        }
        return Promise.resolve(payload);
      } catch (error) {
        return Promise.reject(error);
      }
    }

    const source = {
      trigger: TRIGGER,
      name: SOURCE_NAME,
      // No menu presence: this source is reached by paste, never by typing a
      // trigger, so it contributes no rows and no group title.
      showGroupTitle: false,
      candidates: () => Promise.resolve([]),
      onPick: () => undefined,
      paste,
      codec: {
        clipboardText: (ref) => {
          try {
            const payload = normalizePayload(JSON.parse(ref));
            return payload === undefined ? ref : labelOf(payload);
          } catch {
            return ref;
          }
        },
        serialize: ref => readRef(ref).then(payload => modelBlock(payload)),
      },
    };

    const inject = ['inputTriggers'];

    /**
     * Register the Muse reference source.
     * @param ctx - client root context.
     */
    function apply(ctx) {
      const inputTriggers = ctx.get('inputTriggers');
      if (inputTriggers === undefined) {
        console.error('[muse-resource-reference] inputTriggers service unavailable');
        return;
      }
      ctx.effect(
        () => inputTriggers.registerSource(source),
        'muse-resource-reference: @ source',
      );
    }

    exports.inject = inject;
    exports.apply = apply;
    return module.exports;
  },
});
