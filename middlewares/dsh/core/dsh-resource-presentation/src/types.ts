import type { JsonValue } from "@muse/host-bridge";
import type {
  PresentationReceiptV2,
  PresentationRequestRef,
  PresentationRequestV2
} from "@muse/contract-presentation";

export type PresentationChannel = "ui" | "agent";

/**
 * DSH identity forwarded as a Host scope hint and invocation correlation.
 * These values never grant authority; the Host derives authority from its
 * authenticated connection, binding and policy decision.
 */
export interface PresentationInvocationSource {
  readonly channel: PresentationChannel;
  readonly sessionId: string;
  readonly actorScopeRef?: string;
  readonly workspaceScopeRef?: string;
  readonly turn?: number;
  readonly step?: number;
  readonly toolCallId?: string;
  readonly signal: AbortSignal;
}

export type PresentationStatus =
  | {
    readonly requestRef: PresentationRequestRef;
    readonly state: "pending" | "unknown";
    readonly updatedAt: number;
  }
  | {
    readonly requestRef: PresentationRequestRef;
    readonly state: "terminal";
    readonly updatedAt: number;
    readonly receipt: PresentationReceiptV2;
  };

export interface PresentationCancelResult {
  readonly requestRef: PresentationRequestRef;
  readonly disposition: "accepted" | "already_terminal" | "not_found";
  readonly updatedAt: number;
  readonly receipt?: PresentationReceiptV2;
}

export type ResourceDiscoveryKind = "catalog" | "search" | "deliverable" | "mention" | "card" | "authorized-tool";

export interface ResourceDiscoveryEvidence {
  readonly resourceRef: string;
  readonly source: ResourceDiscoveryKind;
  readonly sourceEventRef?: string;
  readonly summary?: string;
}

export interface RecentResourcePolicy {
  readonly maxAgeMs: number;
  readonly maxEventDistance: number;
}

export interface PresentationReplayState {
  readonly requests: readonly PresentationRequestV2[];
  readonly terminalReceipts: readonly PresentationReceiptV2[];
}

/** Type-only reservation. F0.3 has no semantic projection consumer or runtime. */
export interface ReservedPresentationExtensionPoint {
  readonly namespace: string;
  readonly payload: JsonValue;
}
