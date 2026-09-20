/**
 * Typed contract of `@muse/dsh-client-ui-resource-reference`.
 *
 * The package ships hand-written JavaScript halves (the client half is a DSH
 * client module bundle, the host half a Cordis row), so these declarations are
 * the compile-time face: the session event one `lib/index.js` appends and the
 * payload it carries.
 *
 * No in-repo TypeScript package consumes this module yet; a future consumer
 * imports it type-only (`import type {} from
 * '@muse/dsh-client-ui-resource-reference'`) to pull the `SessionEventMap`
 * merge into its program.
 */

declare module '@deepseek-ai/dsh-session/types' {
  interface SessionEventMap {
    /**
     * One Host resource reference that travelled with a user message.
     *
     * Log-only, non-Surface: the model reads the reference as part of the
     * `user/message` text block, and this event is that block's structured
     * projection (one event per reference, appended right after the message).
     * A reader without this plugin can ignore it without changing model
     * history, `request/header`, or `request/context` reconstruction.
     */
    'muse/resource-reference': MuseResourceReferenceEvent;
  }
}

/** Anchor of one referenced range inside its source surface. */
export interface MuseResourceReferenceAnchor {
  /** Anchor kind; `range` (a top-level block range) today. */
  readonly kind: string;
  /** 0-based index of the first referenced top-level block. */
  readonly startBlock: number;
  /** 0-based index of the last referenced top-level block, inclusive. */
  readonly endBlock: number;
  /** Editor block id of the first referenced block, when the source has one. */
  readonly startBlockRef?: string;
  /** Editor block id of the last referenced block, when the source has one. */
  readonly endBlockRef?: string;
  /** Display label of the range, e.g. `blocks 4–9`. */
  readonly label: string;
}

/** Payload of the `muse/resource-reference` session event. */
export interface MuseResourceReferenceEvent {
  /** Protocol tag: `muse.clipboard/resource-reference/v1`. */
  readonly protocol: string;
  /** Producer of the reference: `host.selection`. */
  readonly source: string;
  /** Opaque Host-owned resource reference; never a device path. */
  readonly resourceRef: string;
  /** Opaque Host-owned view reference, when the source has a view. */
  readonly viewRef?: string;
  /** Mount reference of the Project Workspace mount the source belongs to. */
  readonly mountRef?: string;
  /** Source display name (the view title). */
  readonly displayName: string;
  /** Anchor of the referenced range. */
  readonly anchor?: MuseResourceReferenceAnchor;
  /** Bounded excerpt actually sent to the model (≤ 8192 UTF-8 bytes). */
  readonly excerpt: string;
  /** UTF-8 byte length of `excerpt`. */
  readonly excerptBytes: number;
  /** Whether the excerpt is shorter than the copied selection. */
  readonly truncated: boolean;
  /** Capture time of the reference, Unix epoch milliseconds. */
  readonly capturedAt: number;
  /** Seq of the `user/message` event this reference was sent with. */
  readonly sourceSeq: number;
}
