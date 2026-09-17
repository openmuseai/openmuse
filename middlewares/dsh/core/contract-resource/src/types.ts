import type { Brand, JsonValue } from "@muse/host-bridge";

export type ResourceRef = Brand<string, "ResourceRef">;
export type ResourceRevision = Brand<string, "ResourceRevision">;
export type MaterializationRef = Brand<string, "MaterializationRef">;
export type CommitRef = Brand<string, "ResourceCommitRef">;
export type ProviderReceiptRef = Brand<string, "ProviderReceiptRef">;
export type ResourceEventRef = Brand<string, "ResourceEventRef">;
export type AdapterRef = Brand<string, "AdapterRef">;

export type ResourceCapability = "describe" | "snapshot" | "materialize" | "commit" | "subscribe";
export type FormatConfidence = "claimed" | "sniffed" | "verified";
export type ActiveContentState = "none" | "unknown" | "present" | "blocked";

export interface ResourceDescriptorV1 {
  readonly protocol: "muse.resource/descriptor/v1";
  readonly resourceRef: ResourceRef;
  readonly revision: ResourceRevision;
  readonly displayName: string;
  readonly mediaType: string;
  readonly sizeBytes?: number;
  readonly format: {
    readonly formatId: string;
    readonly confidence: FormatConfidence;
  };
  readonly capabilities: readonly ResourceCapability[];
  readonly security: {
    readonly classification: "public" | "internal" | "confidential" | "restricted";
    readonly activeContent: ActiveContentState;
  };
  /** Reserved metadata is inert transport data. F0 has no Ontology Runtime consumer. */
  readonly extensions?: Readonly<Record<string, JsonValue>>;
}

export type MaterializationKind = "bytes-handle" | "read-file-handle" | "working-copy" |
  "loopback-url" | "remote-url" | "stream-handle";

export interface ResourceMaterializationV1 {
  readonly protocol: "muse.resource/materialization/v1";
  readonly handleRef: MaterializationRef;
  readonly resourceRef: ResourceRef;
  readonly revision: ResourceRevision;
  readonly consumerAdapterRef: AdapterRef;
  readonly kind: MaterializationKind;
  readonly accessMode: "read" | "read-write";
  readonly expiresAt: number;
  readonly sizeBytes?: number;
  readonly digest?: string;
}

export interface ResourceCommitRequestV1 {
  readonly protocol: "muse.resource/commit-request/v1";
  readonly commitRef: CommitRef;
  readonly resourceRef: ResourceRef;
  readonly expectedRevision: ResourceRevision;
  readonly sessionRef: string;
  readonly content: {
    readonly kind: "bytes-handle" | "working-copy";
    readonly handleRef: MaterializationRef;
    readonly digest: string;
  };
  readonly intent: "user-save" | "agent-approved" | "recovery";
  readonly idempotencyKey: string;
}

export type ResourceCommitReceiptV1 =
  | {
    readonly protocol: "muse.resource/commit-receipt/v1";
    readonly result: "committed" | "no-change";
    readonly commitRef: CommitRef;
    readonly resourceRef: ResourceRef;
    readonly newRevision: ResourceRevision;
    readonly providerReceiptRef: ProviderReceiptRef;
  }
  | {
    readonly protocol: "muse.resource/commit-receipt/v1";
    readonly result: "conflict";
    readonly commitRef: CommitRef;
    readonly resourceRef: ResourceRef;
    readonly currentRevision: ResourceRevision;
    readonly compareRef?: string;
  }
  | {
    readonly protocol: "muse.resource/commit-receipt/v1";
    readonly result: "denied" | "unsupported" | "cancelled" | "failed";
    readonly commitRef: CommitRef;
    readonly resourceRef: ResourceRef;
    readonly errorCode?: string;
  };

interface ResourceEventBaseV1 {
  readonly protocol: "muse.resource/event/v1";
  readonly eventRef: ResourceEventRef;
  readonly cursor: string;
  readonly resourceRef: ResourceRef;
  readonly occurredAt: number;
  readonly origin: "ui" | "agent" | "collaboration" | "external" | "recovery";
}

export type ResourceEventV1 =
  | ResourceEventBaseV1 & {
    readonly kind: "changed";
    readonly beforeRevision: ResourceRevision;
    readonly afterRevision: ResourceRevision;
    readonly commandRef?: string;
  }
  | ResourceEventBaseV1 & {
    readonly kind: "moved";
    readonly revision: ResourceRevision;
    readonly previousDisplayName?: string;
    readonly displayName: string;
  }
  | ResourceEventBaseV1 & {
    readonly kind: "deleted";
    readonly revision: ResourceRevision;
  };

export type ResourceSchemaKind = "descriptor" | "materialization" | "commit-request" |
  "commit-receipt" | "event";
export type ResourceWireValueV1 = ResourceDescriptorV1 | ResourceMaterializationV1 |
  ResourceCommitRequestV1 | ResourceCommitReceiptV1 | ResourceEventV1;
