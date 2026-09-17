import { createHash } from "node:crypto";
import { digestInput } from "@muse/host-bridge";
import type { ResourceCommitReceiptV1, ResourceCommitRequestV1 } from "@muse/contract-resource";
import { validateResourceValue } from "@muse/contract-resource";
import { ResourceHostError } from "./errors.js";
import type { ResourceEventLog } from "./event-log.js";
import type { MaterializationManager } from "./materialization-manager.js";
import type { ResourceAuthority, ResourceProvider } from "./types.js";

interface CommitRecord {
  readonly inputDigest: string;
  readonly receipt: ResourceCommitReceiptV1;
}

export class ResourceCommitCoordinator {
  private readonly receipts = new Map<string, CommitRecord>();

  async commit(
    request: ResourceCommitRequestV1,
    context: { readonly authority: ResourceAuthority; readonly consumerAdapterRef: string; readonly now: number },
    provider: ResourceProvider,
    materializations: MaterializationManager,
    events: ResourceEventLog
  ): Promise<ResourceCommitReceiptV1> {
    const validRequest = validateResourceValue<ResourceCommitRequestV1>("commit-request", request);
    this.authorize(validRequest, context.authority);
    const inputDigest = digestInput({
      request: validRequest,
      actorRef: context.authority.actorRef,
      workspaceRef: context.authority.workspaceRef,
      consumerAdapterRef: context.consumerAdapterRef
    });
    const duplicate = this.receipts.get(validRequest.idempotencyKey);
    if (duplicate !== undefined) {
      if (duplicate.inputDigest !== inputDigest) throw new ResourceHostError("IDEMPOTENCY_CONFLICT");
      return structuredClone(duplicate.receipt);
    }

    const data = await materializations.resolve({
      handleRef: validRequest.content.handleRef,
      resourceRef: validRequest.resourceRef,
      revision: validRequest.expectedRevision,
      consumerAdapterRef: context.consumerAdapterRef,
      authority: context.authority,
      accessMode: "read-write"
    });
    if (data.kind !== validRequest.content.kind) {
      throw new ResourceHostError("MATERIALIZATION_KIND_UNSUPPORTED", false, {
        expectedKind: validRequest.content.kind,
        actualKind: data.kind
      });
    }
    if (data.kind === "bytes-handle") {
      const actualDigest = `sha256:${createHash("sha256").update(data.bytes).digest("hex")}`;
      if (actualDigest !== validRequest.content.digest) {
        throw new ResourceHostError("INVALID_INPUT", false, { field: "content.digest" });
      }
    }
    const result = provider.commit === undefined
      ? { result: "unsupported" as const, errorCode: "SAVE_UNSUPPORTED" }
      : await provider.commit(validRequest, data);
    let rawReceipt: unknown;
    if (result.result === "committed" || result.result === "no-change") {
      rawReceipt = {
        protocol: "muse.resource/commit-receipt/v1",
        result: result.result,
        commitRef: validRequest.commitRef,
        resourceRef: validRequest.resourceRef,
        newRevision: result.newRevision,
        providerReceiptRef: result.providerReceiptRef
      };
    } else if (result.result === "conflict") {
      rawReceipt = {
        protocol: "muse.resource/commit-receipt/v1",
        result: "conflict",
        commitRef: validRequest.commitRef,
        resourceRef: validRequest.resourceRef,
        currentRevision: result.currentRevision,
        ...(result.compareRef === undefined ? {} : { compareRef: result.compareRef })
      };
    } else {
      const errorCode = "errorCode" in result ? result.errorCode : undefined;
      rawReceipt = {
        protocol: "muse.resource/commit-receipt/v1",
        result: result.result,
        commitRef: validRequest.commitRef,
        resourceRef: validRequest.resourceRef,
        ...(errorCode === undefined ? {} : { errorCode })
      };
    }
    const receipt = validateResourceValue<ResourceCommitReceiptV1>("commit-receipt", rawReceipt);

    this.receipts.set(validRequest.idempotencyKey, { inputDigest, receipt: structuredClone(receipt) });
    if (receipt.result === "committed") {
      events.append({
        kind: "changed",
        resourceRef: receipt.resourceRef,
        beforeRevision: validRequest.expectedRevision,
        afterRevision: receipt.newRevision,
        commandRef: validRequest.commitRef,
        origin: validRequest.intent === "agent-approved" ? "agent" : validRequest.intent === "recovery" ? "recovery" : "ui",
        occurredAt: context.now
      });
    }
    return structuredClone(receipt);
  }

  get size(): number { return this.receipts.size; }

  clear(): void { this.receipts.clear(); }

  private authorize(request: ResourceCommitRequestV1, authority: ResourceAuthority): void {
    if (!authority.canRead || !authority.canWrite || authority.resourceRef !== request.resourceRef) {
      throw new ResourceHostError("RESOURCE_DENIED");
    }
    if (authority.sessionRef !== request.sessionRef) throw new ResourceHostError("RESOURCE_DENIED");
  }
}
