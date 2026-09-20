# @muse/dsh-client-ui-resource-reference

Carries a Muse Host text selection into a DSH session as a **structured
reference** instead of raw text (chain 2 of the Host ↔ DSH resource-reference
feature; docs `workspace-platform/09-dsh-binding-product-prd.md` RCX-01…RCX-04).

What the user sees: select a long excerpt in the OpenMuse Host editor, copy it,
paste into the DSH panel input box. The composer inserts **one reference chip**
(label + icon, removable as a unit) — never the raw excerpt. Sending the message
gives the model a fenced structured block naming the source, and the session log
gains one `muse/resource-reference` event per reference, derived from the same
block the model read.

## Package halves

| Half | File | Role |
| --- | --- | --- |
| Host | `lib/index.js` | Cordis row. Projects reference blocks out of the logged `user/message` text into `muse/resource-reference` session events. |
| Client | `lib/client.js` | DSH client module. Registers the `muse-resource-reference` `InputTriggerSource` (paste claim + codec) through `ctx.inputTriggers`. |
| Types | `lib/index.d.ts` | `SessionEventMap` merge for the event above. |

The client half declares `dsh.client` (`platform: web`) so the client module
graph serves it; the row itself needs no service.

## Registration

The client half only loads when the package is a mounted Loader row **and** the
package is present in the built closure. Two surfaces outside this package carry
that; `REGISTRATION.md` holds both fragments verbatim.

1. **Patch row** — add to the Muse DSH patch layer
   (`middlewares/dsh/plugins/dsh-appflowy/cordis.patch.yml`, the `- insert:`
   list, beside the `muse-client-ui-workspace-binding` row):

```yaml
    - id: muse-client-ui-resource-reference
      name: '@muse/dsh-client-ui-resource-reference'
```

2. **Closure staging** — `VENDORED_PLUGIN_DIRS` in
   `frontend/client/scripts/lib/muse_windows.py` stages hand-written-`lib/`
   packages into the closure node_modules. Add:

```python
("plugins/dsh-client-ui-resource-reference", "@muse/dsh-client-ui-resource-reference"),
```

Without (1) the composer keeps pasting raw Host text; without (2) the row cannot
resolve and the panel fails to mount the plugin.

## Clipboard format (canonical)

The OpenMuse Host writes three clipboard items on a copy inside a document
editor (`lib/shared/muse_reference_clipboard.dart`,
`.../copy_and_paste/clipboard_service.dart`). The DSH composer reads the second.

| Clipboard item | Content | Reader |
| --- | --- | --- |
| `text/plain` | The selected text, unchanged. | Every application. This is the fallback: the Host writes it unconditionally, so a paste outside Muse keeps working. |
| `text/html` | The copied HTML fragment, prefixed by `<div data-muse-resource-reference="<base64url(utf8(payload))>" data-muse-resource-reference-version="1"></div>`. | The DSH composer. A browser `paste` event exposes only `text/plain` and `text/html`, so the marker rides the HTML item. |
| `io.openmuse.MuseResourceReference` | The payload JSON as UTF-8 text. | Host-to-Host only. A browser clipboard read cannot see a custom platform format, so DSH never depends on it. |

The marker is an HTML **attribute** rather than a comment or a JSON script tag:
an attribute survives the HTML round-trip through a real browser clipboard, and
the base64url alphabet (`A–Z a–z 0–9 - _ =`) contains no HTML metacharacter.
An empty copied fragment still gets the marker element.

### Payload JSON

```json
{
  "protocol": "muse.clipboard/resource-reference/v1",
  "source": "host.selection",
  "resourceRef": "resource.appflowy.document.<viewId>",
  "viewRef": "view.appflowy.document.<viewId>",
  "mountRef": "mount:<sha256>",
  "displayName": "Design doc",
  "anchor": {
    "kind": "range",
    "startBlock": 3,
    "endBlock": 8,
    "startBlockRef": "<editor block id>",
    "endBlockRef": "<editor block id>",
    "label": "blocks 4–9"
  },
  "excerpt": "…",
  "excerptBytes": 8,
  "truncated": false,
  "capturedAt": 1765000000000
}
```

| Field | Type | Contract |
| --- | --- | --- |
| `protocol` | string | Exactly `muse.clipboard/resource-reference/v1`. Any other value is refused. |
| `source` | string | Producer of the reference; `host.selection` today. |
| `resourceRef` | string | Opaque Host-owned reference. Grammar `^[A-Za-z0-9._~-]{1,128}$` — no path separator, no drive letter, no colon. |
| `viewRef` | string? | Opaque view reference, same grammar. Omitted when the source has no view. |
| `mountRef` | string? | Project Workspace mount reference, verbatim as the binding publishes it (`mount:<digest>`). Opaque to DSH; not part of the resource-ref grammar. |
| `displayName` | string | Source name (view title), ≤ 160 characters, non-empty. |
| `anchor` | object | Referenced range. `startBlock`/`endBlock` are 0-based top-level block indices with `endBlock ≥ startBlock`; `*BlockRef` are source-local editor block ids; `label` is bounded display text. |
| `excerpt` | string | The copied text, bounded to **8192 UTF-8 bytes** on a code-point boundary. |
| `excerptBytes` | number | UTF-8 byte length of the `excerpt` as sent. |
| `truncated` | boolean | `true` when the excerpt is shorter than the copied selection. |
| `capturedAt` | number | Capture time, Unix epoch milliseconds. |

Bounds are re-applied by **every** reader: the Host bounds at copy time, the
client half re-bounds while decoding the clipboard (a foreign or hand-edited
payload cannot inject an unbounded excerpt, a non-opaque reference, or an
unknown shape), and the host half re-bounds again on the way into the log.

### Model-visible block

The chip's codec replaces itself with this block inside the user message:

```
<muse-resource-reference>
{"protocol":"muse.clipboard/resource-reference/v1", … }
</muse-resource-reference>
```

The block body is the payload JSON with every `<` written as `\u003c`, so a
copied excerpt that itself contains `</muse-resource-reference>` is data and
cannot terminate the block. JSON escapes keep the parsed value identical, so a
reader that `JSON.parse`s the body reconstructs the payload exactly.

### Reference minting (Host side)

`museDocumentResourceRef(viewId)` / `museDocumentViewRef(viewId)` mint
`resource.appflowy.document.<viewId>` and `view.appflowy.document.<viewId>` from
the AppFlowy view id. They are namespaced so the owning Host can route them back
to a document, and contain no device path: the DSH side stores and echoes them
verbatim and never parses them.

## Data path

```
Host copy            custom_copy_command.dart → ClipboardServiceData{museReference} →
                     clipboard: text/plain + marked text/html + custom format
DSH paste            keymap.ts PASTE_COMMAND reads text/html →
                     InputBar.pasteReference → facade.ts SessionInputShell.pasteReference →
                     InputTriggerController.pasteReference → lib/client.js paste(clipboard)
Chip state           InputState.draft is the chip's clipboardText projection;
                     InputState.occurrences carries {source, ref, label, offset, length}
Send                 submit → serializeReference(source, ref) → lib/client.js codec.serialize
                     → the <muse-resource-reference> block inside the user/message text
Session event        lib/index.js session/event observer → muse/resource-reference
                     {…payload, sourceSeq: <seq of that user/message>}
```

A paste is claimed only when the HTML item carries a marker that decodes to a
valid payload for that protocol. Everything else — plain text, image intake, a
foreign application's HTML — keeps the composer's existing behavior, because the
claim answers `undefined` and the keymap falls through to `pasteText`. A
`ref` that cannot be read back at send time rejects the submit instead of
silently sending the chip's display text, so a corrupt chip can never reach the
model as an unresolvable string.

## Vendored composer extension

The composer had no paste-time extension point, so three hunks were added to the
vendored harness (all documented here because the vendored tree is a pinned
checkout):

| File | Change |
| --- | --- |
| `packages/client/ui-conversation/src/client/contract/input.ts` | `ReferencePaste` type; `ComposerKeyboard.pasteReference`; `InputTriggerController.pasteReference`. |
| `packages/client/ui-conversation/src/client/input/editor/keymap.ts` | `ComposerKeymapHandlers.pasteReference`; `PASTE_COMMAND` offers the `text/html` item before the plain text. |
| `packages/client/ui-conversation/src/client/input/facade.ts` | `SessionInputShell.pasteReference` inserts the claimed reference at the caret span. |
| `packages/client/ui-conversation/src/client/skeleton/InputBar.tsx` | Wires the handler and keeps the busy/locked gate in front of it. |
| `packages/client/ui-input-trigger/src/types.ts` | Optional `InputTriggerSource.paste(clipboard)` hook. |
| `packages/client/ui-input-trigger/src/client/controller.ts` | `InputTriggerController.pasteReference` polls the roster in registration order. |

This is a general composer capability (any reference source may claim a paste),
not Muse-specific behavior in a vendored package.

## Model Experience

- **Prompt content**: each reference adds one fenced block to the user message
  (~40 tokens of metadata plus the excerpt, at most 8192 UTF-8 bytes ≈ 2–3k
  tokens for prose). The excerpt is content the user explicitly selected, so it
  is task input, not overhead.
- **Prompt stability**: the block is appended in document order at the chip's
  position; a draft with the same chips serializes byte-identically, so the
  prefix is stable for KV-cache reuse across sends.
- **No hidden context**: `muse/resource-reference` is a log-only event. It does
  not enter `request/header`, `request/context`, or any model request, and a
  reader without this plugin can ignore it without changing model history.

## Tests

```sh
node --test "tests/*.test.mjs"                      # this package (client decode/codec, host projection)
node_modules/.bin/vitest.cmd run \
  packages/client/ui-conversation packages/client/ui-input-trigger   # vendored composer suites
```

- `tests/client-half.test.mjs` — load through `window.__ModuleLoader__`, then
  drive the registered source: claim/refusal, model block round-trip, byte
  bounds at/over 8192 including multibyte straddles, clamping, plain-text
  fallback.
- `tests/host-half.test.mjs` — drive the `session/event` observer with real
  `user/message` events: one event per reference, multi-reference messages,
  replay dedupe, re-bounding, refusal of non-opaque references.
- Host half of the format (payload encode, bounds, HTML marker, selection-source
  registry): `frontend/client/frontend/appflowy_flutter/test/shared/muse_reference_clipboard_test.dart`.

## Known Limitations and Deferred Work

- **`ignorable: true` is not writable by the current harness.** The session-log
  mechanism expects an out-of-repo event type to carry the persisted envelope's
  `ignorable: true` so a build that does not know `muse/resource-reference` can
  still read the log; `Session.append` exposes no option for it, and the
  sibling Muse journal plugin (`dsh-resource-presentation`) appends its three
  `muse/*` events the same way. This event therefore reads as required for
  readers without this plugin until the harness grows a producer seam
  (`muse/resource-reference` is append-only and additive, so the fix is
  mechanical once that seam exists).
- **Registration row is owned by another half.** The patch row must be added to
  `middlewares/dsh/plugins/dsh-appflowy/cordis.patch.yml` (see
  `REGISTRATION.md`); until it lands, the composer keeps pasting raw Host text.
  The `muse_windows.py` staging entry is applied in the muse-client working tree
  and must survive the closure build.
- **Host coverage is the document surface only.** `custom_copy_command.dart`
  covers copy and cut for the Markdown document editor. Other Host surfaces
  (Word, databases) do not attach a `MuseSelectionReferenceSource` yet, so a
  copy there stays a plain-text copy.
- **`capabilities` is not projected.** The architecture design allows a
  capability list in the model projection; nothing in the current Host contract
  can enumerate per-reference capabilities, so the field is omitted rather than
  guessed.
- **The chip is a one-line capsule.** `ReferenceChipNode` renders icon + label;
  a multi-line reference block (excerpt preview, source line) would need a new
  composer node type and is deferred.
- **References are not openable from DSH yet.** `resourceRef`/`viewRef` are
  minted in the Host namespace and carried through the session log, but the
  DSH-side open routing that consumes them (chain 3) is not part of this chain.
