import type { Brand, JsonValue } from "@muse/host-bridge";

export type AdapterRef = Brand<string, "AdapterRef">;
export type ProbeRef = Brand<string, "ProbeRef">;
export type PresentationRequestRef = Brand<string, "PresentationRequestRef">;
export type RouteAttemptRef = Brand<string, "RouteAttemptRef">;
export type ResourceRef = Brand<string, "ResourceRef">;
export type ResourceRevision = Brand<string, "ResourceRevision">;
export type MaterializationRef = Brand<string, "MaterializationRef">;
export type EngineSessionRef = Brand<string, "EngineSessionRef">;
export type SurfaceInstanceRef = Brand<string, "SurfaceInstanceRef">;

export type EngineMode = "view" | "ephemeral-edit" | "edit";
export type MaterializationKind = "bytes-handle" | "read-file-handle" | "working-copy" |
  "loopback-url" | "remote-url" | "stream-handle";
export type PlacementKind = "desktop-local" | "web-remote" | "mobile-remote";

export interface EngineAdapterManifestV1 {
  readonly manifestVersion: "muse.engine-adapter-manifest/v1";
  readonly adapterId: string;
  readonly adapterVersion: string;
  readonly engine: { readonly vendor: string; readonly engineId: string; readonly engineVersion: string; readonly runtimeDigest?: string };
  readonly placements: readonly PlacementKind[];
  readonly platforms: readonly { readonly os: string; readonly arch: string }[];
  readonly formats: readonly {
    readonly formatId: string;
    readonly mimeTypes: readonly string[];
    readonly extensionsHint: readonly string[];
  }[];
  readonly modes: readonly EngineMode[];
  readonly materializations: readonly MaterializationKind[];
  readonly contextProviders: readonly string[];
  readonly capabilities: readonly ("focus" | "set-active" | "navigate" | "context" | "commit" | "health")[];
  readonly risk: { readonly executesProcess: boolean; readonly executesActiveContent: boolean; readonly requiresGpu: boolean };
}

export interface ProbeRequestV1 {
  readonly protocol: "muse.engine/probe-request/v1";
  readonly probeRef: ProbeRef;
  readonly descriptor: {
    readonly resourceRef: ResourceRef;
    readonly revision: ResourceRevision;
    readonly format: { readonly formatId: string; readonly confidence: "claimed" | "sniffed" | "verified" };
    readonly sizeBytes?: number;
    readonly security: { readonly classification: string; readonly activeContent: "none" | "unknown" | "present" | "blocked" };
  };
  readonly placement: {
    readonly kind: PlacementKind;
    readonly os: string;
    readonly arch: string;
    readonly memoryBudgetBytes: number;
    readonly gpu: boolean;
  };
  readonly requestedMode: "view" | "prefer-edit" | "edit";
  readonly policyRevision: string;
  readonly deadlineAt: number;
  readonly cancellationRef: string;
}

export interface ProbeResultV1 {
  readonly protocol: "muse.engine/probe-result/v1";
  readonly probeRef: ProbeRef;
  readonly available: boolean;
  readonly effectiveModes: readonly EngineMode[];
  readonly materializationKinds: readonly MaterializationKind[];
  readonly limits: { readonly maxBytes: number };
  readonly quality: { readonly fidelity: "native" | "native-partial" | "converted" | "generic"; readonly startupClass: "hot-fast" | "warm-medium" | "cold-slow" };
  readonly warnings: readonly string[];
  readonly probeDigest: string;
  readonly expiresAt: number;
}

export interface OpenEngineSessionRequestV1 {
  readonly protocol: "muse.engine/open-session-request/v1";
  readonly requestRef: PresentationRequestRef;
  readonly attemptRef: RouteAttemptRef;
  readonly resourceRef: ResourceRef;
  readonly baseRevision: ResourceRevision;
  readonly mode: EngineMode;
  readonly materialization: {
    readonly kind: MaterializationKind;
    readonly handleRef: MaterializationRef;
    readonly expiresAt: number;
  };
  readonly surface: {
    readonly windowRef: string;
    readonly placement: "main" | "side-panel" | "floating" | "background";
    readonly reuse: "never" | "compatible" | "resource";
  };
  readonly anchorHint?: { readonly provider: string; readonly value: JsonValue };
  readonly generation: number;
}

export type EngineSessionState = "allocating" | "materializing" | "starting" | "ready" | "focused" |
  "background" | "dirty" | "committing" | "conflict" | "failed" | "closing" | "closed" | "forced-terminated";

export interface EngineSessionHandleV1 {
  readonly protocol: "muse.engine/session-handle/v1";
  readonly sessionRef: EngineSessionRef;
  readonly surfaceInstanceRef: SurfaceInstanceRef;
  readonly adapterRef: AdapterRef;
  readonly resourceRef: ResourceRef;
  readonly baseRevision: ResourceRevision;
  readonly mode: EngineMode;
  readonly generation: number;
  readonly state: EngineSessionState;
}

export interface EngineSessionEventV1 {
  readonly protocol: "muse.engine/session-event/v1";
  readonly eventRef: string;
  readonly cursor: string;
  readonly sessionRef: EngineSessionRef;
  readonly resourceRef: ResourceRef;
  readonly generation: number;
  readonly state: EngineSessionState;
  readonly occurredAt: number;
  readonly details?: Readonly<Record<string, JsonValue>>;
}

export type EngineSessionSchemaKind = "manifest" | "probe-request" | "probe-result" |
  "open-session-request" | "session-handle" | "session-event";
export type EngineSessionWireValueV1 = EngineAdapterManifestV1 | ProbeRequestV1 | ProbeResultV1 |
  OpenEngineSessionRequestV1 | EngineSessionHandleV1 | EngineSessionEventV1;
