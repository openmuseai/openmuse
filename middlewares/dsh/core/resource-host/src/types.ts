import type {
  MaterializationKind,
  ResourceCommitReceiptV1,
  ResourceCommitRequestV1,
  ResourceDescriptorV1,
  ResourceEventV1,
  ResourceMaterializationV1
} from "@muse/contract-resource";

export interface ResourceAuthority {
  readonly actorRef: string;
  readonly workspaceRef: string;
  readonly sessionRef: string;
  readonly resourceRef: string;
  readonly canRead: boolean;
  readonly canWrite: boolean;
}

export type MaterializedData =
  | { readonly kind: "bytes-handle"; readonly bytes: Uint8Array }
  | { readonly kind: "read-file-handle"; readonly path: string }
  | { readonly kind: "working-copy"; readonly path: string }
  | { readonly kind: "loopback-url"; readonly url: string; readonly origin: string }
  | { readonly kind: "remote-url"; readonly url: string; readonly audience: string }
  | { readonly kind: "stream-handle"; readonly streamRef: string };

export interface ProviderMaterialization {
  readonly data: MaterializedData;
  readonly sizeBytes?: number;
  readonly digest?: string;
  dispose(): Promise<void> | void;
}

export type ProviderCommitResult =
  | { readonly result: "committed" | "no-change"; readonly newRevision: string; readonly providerReceiptRef: string }
  | { readonly result: "conflict"; readonly currentRevision: string; readonly compareRef?: string }
  | { readonly result: "denied" | "unsupported" | "cancelled" | "failed"; readonly errorCode?: string };

export interface ResourceProvider {
  readonly providerRef: string;
  readonly generation: number;
  describe(resourceRef: string): Promise<ResourceDescriptorV1> | ResourceDescriptorV1;
  materialize(input: {
    readonly resourceRef: string;
    readonly revision: string;
    readonly kind: MaterializationKind;
    readonly accessMode: "read" | "read-write";
  }): Promise<ProviderMaterialization> | ProviderMaterialization;
  commit?(request: ResourceCommitRequestV1, data: MaterializedData): Promise<ProviderCommitResult> | ProviderCommitResult;
  dispose?(): Promise<void> | void;
}

export interface MaterializeResourceRequest {
  readonly authority: ResourceAuthority;
  readonly revision: string;
  readonly consumerAdapterRef: string;
  readonly kind: MaterializationKind;
  readonly accessMode: "read" | "read-write";
  readonly ownerRef: string;
  readonly ttlMs: number;
}

export interface ResolveMaterializationRequest {
  readonly handleRef: string;
  readonly resourceRef: string;
  readonly revision: string;
  readonly consumerAdapterRef: string;
  readonly authority: Pick<ResourceAuthority, "actorRef" | "workspaceRef" | "sessionRef">;
  readonly accessMode: "read" | "read-write";
}

export interface ResourceHostSnapshot {
  readonly providers: number;
  readonly resourceBindings: number;
  readonly materializations: number;
  readonly writableMaterializations: number;
  readonly eventCount: number;
  readonly commitReceipts: number;
  readonly disposed: boolean;
}

export interface ResourceHostApi {
  describe(authority: ResourceAuthority): Promise<ResourceDescriptorV1>;
  materialize(request: MaterializeResourceRequest): Promise<ResourceMaterializationV1>;
  commit(
    request: ResourceCommitRequestV1,
    context: { readonly authority: ResourceAuthority; readonly consumerAdapterRef: string }
  ): Promise<ResourceCommitReceiptV1>;
  subscribe(afterCursor?: string): readonly ResourceEventV1[];
}
