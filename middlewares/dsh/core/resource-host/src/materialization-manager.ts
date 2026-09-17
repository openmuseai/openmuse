import { randomUUID } from "node:crypto";
import type { ResourceMaterializationV1 } from "@muse/contract-resource";
import { validateResourceValue } from "@muse/contract-resource";
import { ResourceHostError } from "./errors.js";
import type {
  MaterializedData,
  MaterializeResourceRequest,
  ProviderMaterialization,
  ResolveMaterializationRequest,
  ResourceAuthority,
  ResourceProvider
} from "./types.js";

interface MaterializationRecord {
  readonly value: ResourceMaterializationV1;
  readonly ownerRef: string;
  readonly authority: Pick<ResourceAuthority, "actorRef" | "workspaceRef" | "sessionRef">;
  data: MaterializedData;
  readonly disposeProvider: () => Promise<void> | void;
  readonly sequence: number;
  state: "active" | "disposing";
}

export interface MaterializationManagerOptions {
  readonly clock?: () => number;
  readonly createRef?: () => string;
  readonly maxTtlMs?: number;
}

const cloneData = (data: MaterializedData): MaterializedData =>
  data.kind === "bytes-handle" ? { kind: data.kind, bytes: data.bytes.slice() } : structuredClone(data);

export class MaterializationManager {
  private readonly records = new Map<string, MaterializationRecord>();
  private readonly clock: () => number;
  private readonly createRef: () => string;
  private readonly maxTtlMs: number;
  private sequence = 0;
  private disposed = false;

  constructor(options: MaterializationManagerOptions = {}) {
    this.clock = options.clock ?? Date.now;
    this.createRef = options.createRef ?? (() => `materialization.${randomUUID()}`);
    this.maxTtlMs = options.maxTtlMs ?? 5 * 60_000;
  }

  async create(provider: ResourceProvider, request: MaterializeResourceRequest): Promise<ResourceMaterializationV1> {
    this.assertActive();
    this.authorize(request);
    if (!Number.isSafeInteger(request.ttlMs) || request.ttlMs < 1 || request.ttlMs > this.maxTtlMs) {
      throw new ResourceHostError("INVALID_INPUT", false, { field: "ttlMs" });
    }
    if (request.accessMode === "read-write" && request.kind !== "bytes-handle" && request.kind !== "working-copy") {
      throw new ResourceHostError("MATERIALIZATION_KIND_UNSUPPORTED");
    }
    const opened = await provider.materialize({
      resourceRef: request.authority.resourceRef,
      revision: request.revision,
      kind: request.kind,
      accessMode: request.accessMode
    });
    let transferred = false;
    try {
      if (opened.data.kind !== request.kind) {
        throw new ResourceHostError("PROVIDER_CONTRACT_VIOLATION", false, {
          expectedKind: request.kind,
          actualKind: opened.data.kind
        });
      }
      if (this.disposed) throw new ResourceHostError("HOST_DISPOSED");
      const value = validateResourceValue<ResourceMaterializationV1>("materialization", {
        protocol: "muse.resource/materialization/v1",
        handleRef: this.createRef(),
        resourceRef: request.authority.resourceRef,
        revision: request.revision,
        consumerAdapterRef: request.consumerAdapterRef,
        kind: request.kind,
        accessMode: request.accessMode,
        expiresAt: this.clock() + request.ttlMs,
        ...(opened.sizeBytes === undefined ? {} : { sizeBytes: opened.sizeBytes }),
        ...(opened.digest === undefined ? {} : { digest: opened.digest })
      });
      const record: MaterializationRecord = {
        value,
        ownerRef: request.ownerRef,
        authority: {
          actorRef: request.authority.actorRef,
          workspaceRef: request.authority.workspaceRef,
          sessionRef: request.authority.sessionRef
        },
        data: cloneData(opened.data),
        disposeProvider: () => opened.dispose(),
        sequence: ++this.sequence,
        state: "active"
      };
      if (this.records.has(value.handleRef)) {
        throw new ResourceHostError("PROVIDER_CONTRACT_VIOLATION", false, { field: "handleRef" });
      }
      this.records.set(value.handleRef, record);
      transferred = true;
      return structuredClone(value);
    } finally {
      if (!transferred) await opened.dispose();
    }
  }

  async resolve(request: ResolveMaterializationRequest): Promise<MaterializedData> {
    this.assertActive();
    const record = this.records.get(request.handleRef);
    if (record === undefined || record.state !== "active") throw new ResourceHostError("MATERIALIZATION_NOT_FOUND");
    if (record.value.expiresAt <= this.clock()) {
      await this.disposeRecord(record);
      throw new ResourceHostError("MATERIALIZATION_EXPIRED", true);
    }
    if (record.authority.actorRef !== request.authority.actorRef ||
      record.authority.workspaceRef !== request.authority.workspaceRef ||
      record.authority.sessionRef !== request.authority.sessionRef) {
      throw new ResourceHostError("MATERIALIZATION_AUTHORITY_MISMATCH");
    }
    if (record.value.consumerAdapterRef !== request.consumerAdapterRef) {
      throw new ResourceHostError("MATERIALIZATION_CONSUMER_MISMATCH");
    }
    if (record.value.resourceRef !== request.resourceRef) throw new ResourceHostError("MATERIALIZATION_RESOURCE_MISMATCH");
    if (record.value.revision !== request.revision) throw new ResourceHostError("MATERIALIZATION_REVISION_MISMATCH");
    if (request.accessMode === "read-write" && record.value.accessMode !== "read-write") {
      throw new ResourceHostError("MATERIALIZATION_ACCESS_DENIED");
    }
    return cloneData(record.data);
  }

  async revoke(handleRef: string): Promise<void> {
    const record = this.records.get(handleRef);
    if (record !== undefined) await this.disposeRecord(record);
  }

  /** Host-local data-plane write used by an authorized bytes Adapter; never serialized on Host Bridge. */
  async writeBytes(request: Omit<ResolveMaterializationRequest, "accessMode">, bytes: Uint8Array): Promise<void> {
    await this.resolve({ ...request, accessMode: "read-write" });
    const record = this.records.get(request.handleRef);
    if (record === undefined || record.state !== "active" || record.data.kind !== "bytes-handle") {
      throw new ResourceHostError("MATERIALIZATION_KIND_UNSUPPORTED");
    }
    record.data = { kind: "bytes-handle", bytes: bytes.slice() };
  }

  async disposeOwner(ownerRef: string): Promise<void> {
    const records = [...this.records.values()]
      .filter(record => record.ownerRef === ownerRef)
      .sort((left, right) => right.sequence - left.sequence);
    await this.disposeRecords(records);
  }

  async sweepExpired(): Promise<number> {
    const expired = [...this.records.values()]
      .filter(record => record.value.expiresAt <= this.clock())
      .sort((left, right) => right.sequence - left.sequence);
    await this.disposeRecords(expired);
    return expired.length;
  }

  snapshot(): { readonly materializations: number; readonly writableMaterializations: number } {
    const active = [...this.records.values()].filter(record => record.state === "active");
    return {
      materializations: active.length,
      writableMaterializations: active.filter(record => record.value.accessMode === "read-write").length
    };
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    const records = [...this.records.values()].sort((left, right) => right.sequence - left.sequence);
    await this.disposeRecords(records);
  }

  private authorize(request: MaterializeResourceRequest): void {
    if (!request.authority.canRead || request.authority.resourceRef.length === 0 ||
      request.authority.actorRef.length === 0 || request.authority.workspaceRef.length === 0 ||
      request.authority.sessionRef.length === 0) throw new ResourceHostError("RESOURCE_DENIED");
    if (request.accessMode === "read-write" && !request.authority.canWrite) throw new ResourceHostError("RESOURCE_DENIED");
    if (request.consumerAdapterRef.length === 0 || request.ownerRef.length === 0) throw new ResourceHostError("INVALID_INPUT");
  }

  private async disposeRecord(record: MaterializationRecord): Promise<void> {
    if (record.state !== "active") return;
    record.state = "disposing";
    this.records.delete(record.value.handleRef);
    await record.disposeProvider();
  }

  private async disposeRecords(records: readonly MaterializationRecord[]): Promise<void> {
    const failures: unknown[] = [];
    for (const record of records) {
      try {
        await this.disposeRecord(record);
      } catch (error) {
        failures.push(error);
      }
    }
    if (failures.length > 0) throw new AggregateError(failures, "MATERIALIZATION_DISPOSE_FAILED");
  }

  private assertActive(): void {
    if (this.disposed) throw new ResourceHostError("HOST_DISPOSED");
  }
}
