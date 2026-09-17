import type {
  ResourceCommitReceiptV1,
  ResourceCommitRequestV1,
  ResourceDescriptorV1,
  ResourceEventV1,
  ResourceMaterializationV1
} from "@muse/contract-resource";
import { validateResourceValue } from "@muse/contract-resource";
import { ResourceCommitCoordinator } from "./commit-coordinator.js";
import { ResourceHostError } from "./errors.js";
import { ResourceEventLog, type ResourceEventLogOptions } from "./event-log.js";
import { MaterializationManager, type MaterializationManagerOptions } from "./materialization-manager.js";
import { ResourceProviderRegistry } from "./provider-registry.js";
import type {
  MaterializedData,
  MaterializeResourceRequest,
  ResolveMaterializationRequest,
  ResourceAuthority,
  ResourceHostApi,
  ResourceHostSnapshot,
  ResourceProvider
} from "./types.js";

export interface ResourceHostOptions {
  readonly clock?: () => number;
  readonly materializations?: Omit<MaterializationManagerOptions, "clock">;
  readonly events?: ResourceEventLogOptions;
}

export class ResourceHost implements ResourceHostApi {
  readonly registry = new ResourceProviderRegistry();
  readonly materializations: MaterializationManager;
  readonly events: ResourceEventLog;
  readonly commits = new ResourceCommitCoordinator();
  private readonly clock: () => number;
  private disposed = false;

  constructor(options: ResourceHostOptions = {}) {
    this.clock = options.clock ?? Date.now;
    this.materializations = new MaterializationManager({ ...options.materializations, clock: this.clock });
    this.events = new ResourceEventLog(options.events);
  }

  registerProvider(provider: ResourceProvider): () => Promise<void> {
    this.assertActive();
    return this.registry.registerProvider(provider);
  }

  bindResource(resourceRef: string, providerRef: string): () => void {
    this.assertActive();
    return this.registry.bindResource(resourceRef, providerRef);
  }

  async describe(authority: ResourceAuthority): Promise<ResourceDescriptorV1> {
    this.assertActive();
    this.authorizeRead(authority);
    const provider = this.registry.resolve(authority.resourceRef);
    const descriptor = validateResourceValue<ResourceDescriptorV1>("descriptor", await provider.describe(authority.resourceRef));
    if (descriptor.resourceRef !== authority.resourceRef || !descriptor.capabilities.includes("describe")) {
      throw new ResourceHostError("PROVIDER_CONTRACT_VIOLATION");
    }
    return structuredClone(descriptor);
  }

  async materialize(request: MaterializeResourceRequest): Promise<ResourceMaterializationV1> {
    this.assertActive();
    const descriptor = await this.describe(request.authority);
    if (!descriptor.capabilities.includes("materialize")) throw new ResourceHostError("MATERIALIZATION_KIND_UNSUPPORTED");
    if (descriptor.revision !== request.revision) {
      throw new ResourceHostError("REVISION_CONFLICT", true, { currentRevision: descriptor.revision });
    }
    const provider = this.registry.resolve(request.authority.resourceRef);
    return this.materializations.create(provider, request);
  }

  async resolveMaterialization(request: ResolveMaterializationRequest): Promise<MaterializedData> {
    this.assertActive();
    return this.materializations.resolve(request);
  }

  async revokeMaterialization(handleRef: string): Promise<void> {
    await this.materializations.revoke(handleRef);
  }

  async writeMaterializedBytes(
    request: Omit<ResolveMaterializationRequest, "accessMode">,
    bytes: Uint8Array
  ): Promise<void> {
    this.assertActive();
    await this.materializations.writeBytes(request, bytes);
  }

  async disposeOwner(ownerRef: string): Promise<void> {
    await this.materializations.disposeOwner(ownerRef);
  }

  async commit(
    request: ResourceCommitRequestV1,
    context: { readonly authority: ResourceAuthority; readonly consumerAdapterRef: string }
  ): Promise<ResourceCommitReceiptV1> {
    this.assertActive();
    const validRequest = validateResourceValue<ResourceCommitRequestV1>("commit-request", request);
    if (!context.authority.canRead || !context.authority.canWrite ||
      context.authority.resourceRef !== validRequest.resourceRef || context.authority.sessionRef !== validRequest.sessionRef) {
      throw new ResourceHostError("RESOURCE_DENIED");
    }
    const descriptor = await this.describe(context.authority);
    if (!descriptor.capabilities.includes("commit")) {
      return validateResourceValue<ResourceCommitReceiptV1>("commit-receipt", {
        protocol: "muse.resource/commit-receipt/v1",
        result: "unsupported",
        commitRef: validRequest.commitRef,
        resourceRef: validRequest.resourceRef,
        errorCode: "SAVE_UNSUPPORTED"
      });
    }
    const provider = this.registry.resolve(validRequest.resourceRef);
    return this.commits.commit(validRequest, { ...context, now: this.clock() }, provider, this.materializations, this.events);
  }

  subscribe(afterCursor?: string): readonly ResourceEventV1[] {
    this.assertActive();
    return this.events.read(afterCursor);
  }

  snapshot(): ResourceHostSnapshot {
    const registry = this.registry.snapshot();
    const materializations = this.materializations.snapshot();
    return {
      ...registry,
      ...materializations,
      eventCount: this.events.size,
      commitReceipts: this.commits.size,
      disposed: this.disposed
    };
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    const failures: unknown[] = [];
    try {
      await this.materializations.dispose();
    } catch (error) {
      failures.push(error);
    }
    try {
      await this.registry.dispose();
    } catch (error) {
      failures.push(error);
    }
    this.commits.clear();
    if (failures.length > 0) throw new AggregateError(failures, "RESOURCE_HOST_DISPOSE_FAILED");
  }

  private authorizeRead(authority: ResourceAuthority): void {
    if (!authority.canRead || authority.resourceRef.length === 0 || authority.actorRef.length === 0 ||
      authority.workspaceRef.length === 0 || authority.sessionRef.length === 0) {
      throw new ResourceHostError("RESOURCE_DENIED");
    }
  }

  private assertActive(): void {
    if (this.disposed) throw new ResourceHostError("HOST_DISPOSED");
  }
}
