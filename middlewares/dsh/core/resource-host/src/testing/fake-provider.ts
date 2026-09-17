import { createHash } from "node:crypto";
import type { MaterializationKind, ResourceDescriptorV1 } from "@muse/contract-resource";
import { validateResourceValue } from "@muse/contract-resource";
import { ResourceHostError } from "../errors.js";
import type { MaterializedData, ProviderCommitResult, ProviderMaterialization, ResourceProvider } from "../types.js";

interface FakeResource {
  readonly resourceRef: string;
  readonly displayName: string;
  readonly mediaType: string;
  readonly formatId: string;
  readonly capabilities: readonly ("describe" | "snapshot" | "materialize" | "commit" | "subscribe")[];
  bytes: Uint8Array;
  revision: number;
}

export interface FakeResourceInput {
  readonly resourceRef: string;
  readonly displayName: string;
  readonly mediaType?: string;
  readonly formatId?: string;
  readonly bytes?: Uint8Array;
  readonly writable?: boolean;
}

export type FakeProviderFault = "describe" | "materialize" | "commit";

export class FakeResourceProvider implements ResourceProvider {
  private readonly resources = new Map<string, FakeResource>();
  private readonly faults = new Set<FakeProviderFault>();
  private nextReceipt = 1;
  private activeMaterializations = 0;
  private disposedMaterializations = 0;
  private providerDisposed = false;

  constructor(
    readonly providerRef = "provider.fake",
    readonly generation = 1,
    resources: readonly FakeResourceInput[] = []
  ) {
    for (const resource of resources) this.add(resource);
  }

  add(input: FakeResourceInput): void {
    if (this.resources.has(input.resourceRef)) throw new ResourceHostError("RESOURCE_ALREADY_BOUND");
    const writable = input.writable ?? true;
    this.resources.set(input.resourceRef, {
      resourceRef: input.resourceRef,
      displayName: input.displayName,
      mediaType: input.mediaType ?? "application/octet-stream",
      formatId: input.formatId ?? "binary.unknown",
      capabilities: writable
        ? ["describe", "snapshot", "materialize", "commit", "subscribe"]
        : ["describe", "snapshot", "materialize", "subscribe"],
      bytes: input.bytes?.slice() ?? new Uint8Array(),
      revision: 1
    });
  }

  failNext(operation: FakeProviderFault): void { this.faults.add(operation); }

  describe(resourceRef: string): ResourceDescriptorV1 {
    this.consumeFault("describe");
    const resource = this.get(resourceRef);
    return validateResourceValue<ResourceDescriptorV1>("descriptor", {
      protocol: "muse.resource/descriptor/v1",
      resourceRef: resource.resourceRef,
      revision: this.revisionOf(resource),
      displayName: resource.displayName,
      mediaType: resource.mediaType,
      sizeBytes: resource.bytes.byteLength,
      format: { formatId: resource.formatId, confidence: "verified" },
      capabilities: resource.capabilities,
      security: { classification: "internal", activeContent: "none" }
    });
  }

  materialize(input: {
    readonly resourceRef: string;
    readonly revision: string;
    readonly kind: MaterializationKind;
    readonly accessMode: "read" | "read-write";
  }): ProviderMaterialization {
    this.consumeFault("materialize");
    const resource = this.get(input.resourceRef);
    if (input.revision !== this.revisionOf(resource)) throw new ResourceHostError("REVISION_CONFLICT", true);
    if (input.kind !== "bytes-handle") throw new ResourceHostError("MATERIALIZATION_KIND_UNSUPPORTED");
    if (input.accessMode === "read-write" && !resource.capabilities.includes("commit")) throw new ResourceHostError("RESOURCE_DENIED");
    this.activeMaterializations++;
    let disposed = false;
    return {
      data: { kind: "bytes-handle", bytes: resource.bytes.slice() },
      sizeBytes: resource.bytes.byteLength,
      digest: this.digest(resource.bytes),
      dispose: () => {
        if (disposed) return;
        disposed = true;
        this.activeMaterializations--;
        this.disposedMaterializations++;
      }
    };
  }

  commit(request: { readonly resourceRef: string; readonly expectedRevision: string }, data: MaterializedData): ProviderCommitResult {
    this.consumeFault("commit");
    const resource = this.get(request.resourceRef);
    if (request.expectedRevision !== this.revisionOf(resource)) {
      return { result: "conflict", currentRevision: this.revisionOf(resource), compareRef: `compare.${resource.revision}` };
    }
    if (data.kind !== "bytes-handle") return { result: "unsupported", errorCode: "FAKE_BYTES_ONLY" };
    if (this.digest(resource.bytes) === this.digest(data.bytes)) {
      return { result: "no-change", newRevision: this.revisionOf(resource), providerReceiptRef: `provider-receipt.${this.nextReceipt++}` };
    }
    resource.bytes = data.bytes.slice();
    resource.revision++;
    return { result: "committed", newRevision: this.revisionOf(resource), providerReceiptRef: `provider-receipt.${this.nextReceipt++}` };
  }

  replaceExternally(resourceRef: string, bytes: Uint8Array): string {
    const resource = this.get(resourceRef);
    resource.bytes = bytes.slice();
    resource.revision++;
    return this.revisionOf(resource);
  }

  readBytes(resourceRef: string): Uint8Array { return this.get(resourceRef).bytes.slice(); }

  counters(): { readonly activeMaterializations: number; readonly disposedMaterializations: number; readonly providerDisposed: boolean } {
    return { activeMaterializations: this.activeMaterializations, disposedMaterializations: this.disposedMaterializations, providerDisposed: this.providerDisposed };
  }

  dispose(): void { this.providerDisposed = true; }

  private consumeFault(operation: FakeProviderFault): void {
    if (!this.faults.delete(operation)) return;
    throw new Error(`FAKE_${operation.toUpperCase()}_FAULT`);
  }

  private get(resourceRef: string): FakeResource {
    const resource = this.resources.get(resourceRef);
    if (resource === undefined) throw new ResourceHostError("RESOURCE_NOT_FOUND");
    return resource;
  }

  private revisionOf(resource: FakeResource): string { return `rev.fake.${resource.revision}`; }

  private digest(bytes: Uint8Array): string { return `sha256:${createHash("sha256").update(bytes).digest("hex")}`; }
}
