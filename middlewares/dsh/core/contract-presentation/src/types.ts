import type { Brand, JsonValue } from "@muse/host-bridge";

export type PresentationRequestRef = Brand<string, "PresentationRequestRef">;
export type RouteAttemptRef = Brand<string, "RouteAttemptRef">;
export type RouteDecisionRef = Brand<string, "RouteDecisionRef">;
export type PresentationReceiptRef = Brand<string, "PresentationReceiptRef">;
export type ResourceRef = Brand<string, "ResourceRef">;
export type ResourceRevision = Brand<string, "ResourceRevision">;
export type EngineSessionRef = Brand<string, "EngineSessionRef">;
export type SurfaceInstanceRef = Brand<string, "SurfaceInstanceRef">;
export type AdapterRef = Brand<string, "AdapterRef">;

export type RequestedMode = "view" | "prefer-edit" | "edit";
export type EffectiveMode = "view" | "ephemeral-edit" | "edit";
export type PlacementHint = "current-window" | "new-window" | "side-panel" | "background";

export interface AnchorHintV1 {
  readonly provider: string;
  readonly value: JsonValue;
}

export interface PresentationRequestV2 {
  readonly protocol: "muse.presentation/request/v2";
  readonly requestRef: PresentationRequestRef;
  readonly resourceRef: ResourceRef;
  readonly disposition: "open" | "focus";
  readonly requestedMode: RequestedMode;
  readonly anchorHint?: AnchorHintV1;
  readonly placementHint: PlacementHint;
  readonly cause: {
    readonly kind: "user" | "dsh-deliverable" | "dsh-mention" | "dsh-card" | "agent-tool" | "restore";
    readonly sessionRef?: string;
    readonly eventRef?: string;
  };
  readonly requestedAt: number;
}

export interface RouteCandidateV2 {
  readonly adapterRef: AdapterRef;
  readonly available: boolean;
  readonly effectiveModes: readonly EffectiveMode[];
  readonly score: number;
  readonly reasonCodes: readonly string[];
}

export interface RouteDecisionV2 {
  readonly protocol: "muse.presentation/route-decision/v2";
  readonly decisionRef: RouteDecisionRef;
  readonly requestRef: PresentationRequestRef;
  readonly attemptRef: RouteAttemptRef;
  readonly selectedAdapterRef: AdapterRef;
  readonly effectiveMode: EffectiveMode;
  readonly reasonCodes: readonly string[];
  readonly alternatives: readonly RouteCandidateV2[];
  readonly decidedAt: number;
}

interface PresentationReceiptBaseV2 {
  readonly protocol: "muse.presentation/receipt/v2";
  readonly receiptRef: PresentationReceiptRef;
  readonly requestRef: PresentationRequestRef;
  readonly attemptRef: RouteAttemptRef;
  readonly completedAt: number;
  readonly traceRef: string;
}

export type PresentationReceiptV2 =
  | PresentationReceiptBaseV2 & {
    readonly result: "opened" | "focused" | "fallback";
    readonly effectiveMode: EffectiveMode;
    readonly selectedAdapterRef: AdapterRef;
    readonly resourceRef: ResourceRef;
    readonly revision: ResourceRevision;
    readonly sessionRef: EngineSessionRef;
    readonly surfaceInstanceRef: SurfaceInstanceRef;
    readonly warnings: readonly string[];
  }
  | PresentationReceiptBaseV2 & {
    readonly result: "unsupported" | "cancelled" | "denied" | "failed";
    readonly errorCode: string;
    readonly retryable: boolean;
  };

export type PresentationSchemaKind = "request" | "route-decision" | "receipt";
export type PresentationWireValueV2 = PresentationRequestV2 | RouteDecisionV2 | PresentationReceiptV2;
