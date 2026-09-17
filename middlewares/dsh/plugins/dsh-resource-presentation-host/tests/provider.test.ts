import { Context, Service } from "@deepseek-ai/cordis";
import { describe, expect, it } from "vitest";
import {
  type PresentationReceiptV2,
  type PresentationRequestV2
} from "@muse/contract-presentation";
import {
  RESOURCE_PRESENTATION_FAMILY,
  RESOURCE_PRESENTATION_OPERATIONS,
  presentationOperationSchema,
  presentationOperationSchemaDigest
} from "@muse/dsh-resource-presentation";
import {
  HARD_LIMITS,
  canonicalizeJson,
  type CapabilityDescriptor,
  type InvokeRequestPayload,
  type InvokeResponsePayload,
  type JsonValue,
  type SchemaResourceV1,
  type WireEnvelope
} from "@muse/host-bridge";
import type {
  DshInvocationSource,
  MuseHostReadySession,
  MuseHostRequestKind,
  MuseHostRequestOptions,
  MuseHostStateSnapshot
} from "@muse/host-bridge/dsh";
import { ResourceHost } from "@muse/resource-host";
import { FakeResourceProvider } from "@muse/resource-host/testing";
import { HostOpenResourceService, PresentationProviderError } from "../src/index.js";

const schemaResource = (operation: "request" | "status" | "cancel", side: "input" | "output"): SchemaResourceV1 => {
  const schema = presentationOperationSchema(operation, side);
  return {
    sha256: presentationOperationSchemaDigest(operation, side) as never,
    byteLength: canonicalizeJson(schema).byteLength,
    draft: "2020-12",
    inline: schema
  };
};

const descriptor: CapabilityDescriptor = {
  descriptorId: "resource.presentation.fake" as never,
  revision: "descriptor.1" as never,
  familyId: RESOURCE_PRESENTATION_FAMILY,
  contractVersion: { major: 2, minor: 0 },
  providerInstanceId: "provider.fake" as never,
  operations: (["request", "status", "cancel"] as const).map(operation => ({
    operationId: RESOURCE_PRESENTATION_OPERATIONS[operation],
    effect: operation === "status" ? "read" : "local_write",
    inputSchema: schemaResource(operation, "input"),
    outputSchema: schemaResource(operation, "output"),
    cancellable: true,
    idempotency: operation === "request" ? "required" : "optional"
  })),
  events: []
};

const request = (ref = "preq.host-test"): PresentationRequestV2 => ({
  protocol: "muse.presentation/request/v2",
  requestRef: ref as never,
  resourceRef: "resource.fake" as never,
  disposition: "open",
  requestedMode: "prefer-edit",
  placementHint: "side-panel",
  cause: { kind: "dsh-card", sessionRef: "session.fake" },
  requestedAt: 1
});

const receipt = (ref = "preq.host-test"): PresentationReceiptV2 => ({
  protocol: "muse.presentation/receipt/v2",
  receiptRef: `prec.${ref}` as never,
  requestRef: ref as never,
  attemptRef: `attempt.${ref}` as never,
  completedAt: 2,
  traceRef: `trace.${ref}`,
  result: "opened",
  effectiveMode: "edit",
  selectedAdapterRef: "ioffice~1.0.0" as never,
  resourceRef: "resource.fake" as never,
  revision: "revision.1" as never,
  sessionRef: "engine.1" as never,
  surfaceInstanceRef: "surface.1" as never,
  warnings: []
});

const envelope = (kind: WireEnvelope["kind"], payload: JsonValue): WireEnvelope => ({
  protocol: "muse-bridge", major: 1, minor: 0, kind,
  requestId: "transport.request" as never,
  hostSessionId: "host.session" as never,
  sentAt: Date.now(), payload
});

class FakeMuseHost extends Service {
  readonly requests: { kind: MuseHostRequestKind; payload: JsonValue }[] = [];
  readonly invocations: { payload: InvokeRequestPayload; source: DshInvocationSource }[] = [];
  compatible = true;
  paginated = false;
  mismatchReceipt = false;

  constructor(ctx: Context) { super(ctx, "museHost"); }
  snapshot(): MuseHostStateSnapshot { return { state: "ready", hostGeneration: "host.1" }; }
  connect(): Promise<MuseHostReadySession> {
    return Promise.resolve({
      transport: {} as never, connection: {} as never,
      hello: {
        selectedVersion: { major: 1, minor: 0 }, features: [], limits: HARD_LIMITS,
        hostSessionId: "host.session" as never, hostGeneration: "host.1" as never,
        serverTime: Date.now(), clockSkewToleranceMs: 1000, authorityRevision: "authority.1"
      }
    });
  }
  request(kind: MuseHostRequestKind, payload: JsonValue, _options?: MuseHostRequestOptions): Promise<WireEnvelope> {
    this.requests.push({ kind, payload });
    if (kind === "discover.request") {
      if (this.paginated && !(payload as { cursor?: string }).cursor) {
        return Promise.resolve(envelope("discover.response", {
          ok: true, value: { registryRevision: "registry.1", descriptors: [], nextCursor: "cursor.next" }
        } as unknown as JsonValue));
      }
      const selected = this.compatible ? descriptor : { ...descriptor, contractVersion: { major: 1, minor: 0 } };
      return Promise.resolve(envelope("discover.response", {
        ok: true, value: { registryRevision: "registry.1", descriptors: [selected] }
      } as unknown as JsonValue));
    }
    if (kind === "bind.request") {
      return Promise.resolve(envelope("bind.response", {
        ok: true,
        value: {
          bindingId: `binding.${this.requests.length}`,
          descriptorId: descriptor.descriptorId,
          descriptorRevision: descriptor.revision,
          providerInstanceId: descriptor.providerInstanceId,
          hostGeneration: "host.1",
          scopeRef: "scope.host-authorized",
          expiresAt: Date.now() + 60_000,
          operations: descriptor.operations.map(operation => ({
            operationId: operation.operationId,
            effect: operation.effect,
            inputSchemaDigest: operation.inputSchema.sha256,
            outputSchemaDigest: operation.outputSchema.sha256,
            cancellable: operation.cancellable,
            idempotency: operation.idempotency
          }))
        }
      } as unknown as JsonValue));
    }
    throw new Error(`unexpected request ${kind}`);
  }
  invoke(payload: InvokeRequestPayload, source: DshInvocationSource): Promise<InvokeResponsePayload> {
    this.invocations.push({ payload, source });
    const input = payload.input as { requestRef: string };
    let value: JsonValue;
    if (payload.operationId === RESOURCE_PRESENTATION_OPERATIONS.request) {
      value = receipt(this.mismatchReceipt ? "preq.wrong" : input.requestRef) as unknown as JsonValue;
    }
    else if (payload.operationId === RESOURCE_PRESENTATION_OPERATIONS.status) {
      value = { requestRef: input.requestRef, state: "pending", updatedAt: 3 };
    } else value = { requestRef: input.requestRef, disposition: "accepted", updatedAt: 4 };
    return Promise.resolve({
      ok: true, value,
      receipt: {
        receiptId: "bridge.receipt" as never, requestId: "transport.request" as never,
        traceId: payload.traceId, hostSessionId: "host.session" as never,
        hostGeneration: "host.1" as never, bindingId: payload.bindingId,
        operationId: payload.operationId, policyDecision: "allow",
        status: "applied_local", issuedAt: Date.now()
      }
    });
  }
  close(): Promise<void> { return Promise.resolve(); }
}

class ResourceBackedMuseHost extends FakeMuseHost {
  readonly resourceHost = new ResourceHost();
  readonly resourceProvider = new FakeResourceProvider("provider.f0-2", 1, [{
    resourceRef: "resource.fake",
    displayName: "Architecture.docx",
    mediaType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    formatId: "office.docx",
    bytes: new Uint8Array([1, 2, 3])
  }]);

  constructor(ctx: Context) {
    super(ctx);
    this.resourceHost.registerProvider(this.resourceProvider);
    this.resourceHost.bindResource("resource.fake", this.resourceProvider.providerRef);
  }

  override async invoke(payload: InvokeRequestPayload, source: DshInvocationSource): Promise<InvokeResponsePayload> {
    if (payload.operationId === RESOURCE_PRESENTATION_OPERATIONS.request) {
      const input = payload.input as unknown as PresentationRequestV2;
      // Authority is created from Host-owned authenticated facts, never copied from wire input.
      await this.resourceHost.describe({
        actorRef: "actor.authenticated",
        workspaceRef: "workspace.bound",
        sessionRef: source.sessionId ?? "session.bound",
        resourceRef: input.resourceRef,
        canRead: true,
        canWrite: false
      });
    }
    return super.invoke(payload, source);
  }
}

const source = (sessionId = "session.raw-local-id") => ({
  channel: "ui" as const,
  sessionId,
  actorScopeRef: "actor.hint",
  workspaceScopeRef: "workspace.hint",
  signal: new AbortController().signal
});

describe("HostOpenResourceService", () => {
  it("discovers, binds scoped authority hints and invokes without authority flags", async () => {
    const ctx = new Context();
    await ctx.plugin(FakeMuseHost);
    const service = new HostOpenResourceService(ctx);
    const localSessionId = "/Users/private/session";
    await expect(service.request(request(), source(localSessionId))).resolves.toEqual(receipt());
    const host = ctx.museHost as FakeMuseHost;
    expect(host.requests[0]?.kind).toBe("discover.request");
    const refs = (host.requests[0]?.payload as { scopeHint: { refs: Record<string, string> } }).scopeHint.refs;
    expect(refs).toMatchObject({ "muse.actor": "actor.hint", "muse.workspace": "workspace.hint" });
    expect(refs["muse.session"]).toMatch(/^session\.[a-f0-9]{32}$/u);
    expect(JSON.stringify(refs)).not.toContain(localSessionId);
    expect(JSON.stringify(host.requests)).not.toMatch(/canRead|canWrite|authority/iu);
    expect(host.invocations[0]?.payload).toMatchObject({
      operationId: RESOURCE_PRESENTATION_OPERATIONS.request,
      idempotencyKey: "preq.host-test",
      cancellationId: "preq.host-test"
    });
    expect(host.invocations[0]?.source.sessionId).toBe(localSessionId);
    await service.dispose();
    expect(service.snapshot()).toEqual({ bindings: 0, terminalReceipts: 1, active: 0 });
    await ctx.fiber.dispose();
  });

  it("deduplicates a terminal request and serves status/cancel from the receipt cache", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    const service = new HostOpenResourceService(ctx);
    await Promise.all([service.request(request(), source()), service.request(request(), source())]);
    const host = ctx.museHost as FakeMuseHost;
    expect(host.invocations).toHaveLength(1);
    await expect(service.request({ ...request(), resourceRef: "resource.different" as never }, source()))
      .rejects.toMatchObject({ code: "IDEMPOTENCY_CONFLICT" });
    expect(host.invocations).toHaveLength(1);
    await expect(service.status("preq.host-test" as never, source())).resolves.toMatchObject({ state: "terminal" });
    await expect(service.cancel("preq.host-test" as never, source())).resolves.toMatchObject({ disposition: "already_terminal" });
    expect(host.invocations).toHaveLength(1);
    await ctx.fiber.dispose();
  });

  it("fails clearly when no compatible Host Provider exists", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    (ctx.museHost as FakeMuseHost).compatible = false;
    const service = new HostOpenResourceService(ctx);
    await expect(service.request(request(), source())).rejects.toMatchObject({
      code: "CAPABILITY_UNAVAILABLE"
    });
    await ctx.fiber.dispose();
  });

  it("walks paginated discovery before binding", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    (ctx.museHost as FakeMuseHost).paginated = true;
    const service = new HostOpenResourceService(ctx, { maxTerminalReceipts: 1 });
    await expect(service.request(request(), source())).resolves.toMatchObject({ result: "opened" });
    await service.request(request("preq.page-second"), source());
    expect((ctx.museHost as FakeMuseHost).requests.filter(item => item.kind === "discover.request")).toHaveLength(2);
    expect(service.snapshot().terminalReceipts).toBe(1);
    await ctx.fiber.dispose();
  });

  it("validates uncached status/cancel responses", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    const service = new HostOpenResourceService(ctx);
    await expect(service.status("preq.pending" as never, source())).resolves.toEqual({
      requestRef: "preq.pending", state: "pending", updatedAt: 3
    });
    await expect(service.cancel("preq.pending" as never, source())).resolves.toEqual({
      requestRef: "preq.pending", disposition: "accepted", updatedAt: 4
    });
    expect((ctx.museHost as FakeMuseHost).invocations.map(item => item.payload.operationId)).toEqual([
      RESOURCE_PRESENTATION_OPERATIONS.status, RESOURCE_PRESENTATION_OPERATIONS.cancel
    ]);
    await ctx.fiber.dispose();
  });

  it("rejects a terminal receipt for a different semantic request", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    (ctx.museHost as FakeMuseHost).mismatchReceipt = true;
    const service = new HostOpenResourceService(ctx);
    await expect(service.request(request(), source())).rejects.toMatchObject({ code: "REQUEST_REF_MISMATCH" });
    await ctx.fiber.dispose();
  });

  it("refreshes the binding after Host invalidation", async () => {
    const ctx = new Context(); await ctx.plugin(FakeMuseHost);
    const service = new HostOpenResourceService(ctx);
    await service.request(request("preq.first"), source());
    const bindingId = (ctx.museHost as FakeMuseHost).invocations[0]?.payload.bindingId;
    const invalidation: import("@muse/host-bridge").BridgeEventPayload = {
      subscriptionId: "subscription.1" as never,
      cursor: "1" as never,
      occurredAt: Date.now(),
      hostGeneration: "host.1" as never,
      data: { eventKind: "binding.invalidated", bindingId: bindingId!, reason: "revoked" }
    };
    ctx.emit("museHost/event", invalidation);
    await service.request(request("preq.second"), source());
    expect((ctx.museHost as FakeMuseHost).requests.filter(item => item.kind === "bind.request")).toHaveLength(2);
    await ctx.fiber.dispose();
  });

  it("crosses the F0.2 ResourceHost boundary with its Fake ResourceProvider", async () => {
    const ctx = new Context(); await ctx.plugin(ResourceBackedMuseHost);
    const service = new HostOpenResourceService(ctx);
    await expect(service.request(request(), source())).resolves.toMatchObject({
      result: "opened", resourceRef: "resource.fake"
    });
    const host = ctx.museHost as ResourceBackedMuseHost;
    expect(host.resourceHost.snapshot()).toMatchObject({ providers: 1, resourceBindings: 1 });
    await service.dispose();
    await host.resourceHost.dispose();
    expect(host.resourceProvider.counters().providerDisposed).toBe(true);
    await ctx.fiber.dispose();
  });
});
