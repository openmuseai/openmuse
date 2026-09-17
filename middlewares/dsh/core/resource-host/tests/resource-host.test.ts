import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import { validateResourceValue, type ResourceCommitRequestV1, type ResourceDescriptorV1 } from "@muse/contract-resource";
import {
  MaterializationManager,
  ResourceHost,
  ResourceHostError,
  ResourceProviderRegistry,
  type ResourceAuthority,
  type ResourceProvider
} from "../src/index.js";
import { FakeResourceProvider } from "../src/testing/index.js";

const bytes = (value: string): Uint8Array => new TextEncoder().encode(value);
const digest = (value: Uint8Array): string => `sha256:${createHash("sha256").update(value).digest("hex")}`;
const resourceRef = "resource.fake.1";
const adapterRef = "muse.fake.adapter~1.0.0";
const authority: ResourceAuthority = {
  actorRef: "actor.1",
  workspaceRef: "workspace.1",
  sessionRef: "engine-session.1",
  resourceRef,
  canRead: true,
  canWrite: true
};

const createRuntime = (options: ConstructorParameters<typeof ResourceHost>[0] = {}) => {
  const host = new ResourceHost(options);
  const provider = new FakeResourceProvider("provider.fake", 1, [{
    resourceRef,
    displayName: "draft.docx",
    mediaType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    formatId: "ooxml.word",
    bytes: bytes("v1")
  }]);
  host.registerProvider(provider);
  host.bindResource(resourceRef, provider.providerRef);
  return { host, provider };
};

const materializeWritable = async (host: ResourceHost, ownerRef = "owner.1") => host.materialize({
  authority,
  revision: "rev.fake.1",
  consumerAdapterRef: adapterRef,
  kind: "bytes-handle",
  accessMode: "read-write",
  ownerRef,
  ttlMs: 1_000
});

const commitRequest = (handleRef: string, content: Uint8Array, overrides: Partial<Record<"commitRef" | "idempotencyKey" | "expectedRevision", string>> = {}): ResourceCommitRequestV1 =>
  validateResourceValue<ResourceCommitRequestV1>("commit-request", {
    protocol: "muse.resource/commit-request/v1",
    commitRef: overrides.commitRef ?? "commit.1",
    resourceRef,
    expectedRevision: overrides.expectedRevision ?? "rev.fake.1",
    sessionRef: authority.sessionRef,
    content: { kind: "bytes-handle", handleRef, digest: digest(content) },
    intent: "user-save",
    idempotencyKey: overrides.idempotencyKey ?? "idem.1"
  });

describe("ResourceProviderRegistry", () => {
  it("registers an explicit resource binding and disposes it with its provider", async () => {
    const registry = new ResourceProviderRegistry();
    const provider = new FakeResourceProvider();
    const disposeProvider = registry.registerProvider(provider);
    const disposeBinding = registry.bindResource(resourceRef, provider.providerRef);
    expect(registry.resolve(resourceRef)).toBe(provider);
    disposeBinding();
    expect(() => registry.resolve(resourceRef)).toThrowError(expect.objectContaining({ code: "RESOURCE_NOT_FOUND" }));
    await disposeProvider();
    expect(provider.counters().providerDisposed).toBe(true);
  });

  it("rejects duplicate and stale provider generations", async () => {
    const registry = new ResourceProviderRegistry();
    const first = new FakeResourceProvider("provider.same", 1);
    const dispose = registry.registerProvider(first);
    expect(() => registry.registerProvider(new FakeResourceProvider("provider.same", 2)))
      .toThrowError(expect.objectContaining({ code: "PROVIDER_ALREADY_REGISTERED" }));
    await dispose();
    expect(() => registry.registerProvider(new FakeResourceProvider("provider.same", 1)))
      .toThrowError(expect.objectContaining({ code: "PROVIDER_GENERATION_STALE" }));
    registry.registerProvider(new FakeResourceProvider("provider.same", 2));
    await registry.dispose();
  });
});

describe("ResourceHost authority and describe", () => {
  it("returns a validated descriptor only for an authorized binding", async () => {
    const { host } = createRuntime();
    await expect(host.describe(authority)).resolves.toMatchObject({ resourceRef, revision: "rev.fake.1" });
    await expect(host.describe({ ...authority, canRead: false })).rejects.toMatchObject({ code: "RESOURCE_DENIED" });
    await expect(host.describe({ ...authority, resourceRef: "resource.unknown" })).rejects.toMatchObject({ code: "RESOURCE_NOT_FOUND" });
    await host.dispose();
  });

  it("rejects a provider descriptor for a different resource", async () => {
    const host = new ResourceHost();
    const valid = new FakeResourceProvider("provider.bad", 1, [{ resourceRef, displayName: "x", bytes: bytes("x") }]);
    const provider: ResourceProvider = {
      ...valid,
      providerRef: valid.providerRef,
      generation: valid.generation,
      describe: () => ({ ...valid.describe(resourceRef), resourceRef: "resource.other" } as ResourceDescriptorV1),
      materialize: input => valid.materialize(input)
    };
    host.registerProvider(provider); host.bindResource(resourceRef, provider.providerRef);
    await expect(host.describe(authority)).rejects.toMatchObject({ code: "PROVIDER_CONTRACT_VIOLATION" });
    await host.dispose();
  });

  it("propagates a describe fault without mutating Host ownership", async () => {
    const { host, provider } = createRuntime();
    provider.failNext("describe");
    await expect(host.describe(authority)).rejects.toThrow("FAKE_DESCRIBE_FAULT");
    expect(host.snapshot()).toMatchObject({ providers: 1, resourceBindings: 1, materializations: 0, commitReceipts: 0 });
    await host.dispose();
  });
});

describe("MaterializationManager", () => {
  it("issues a public opaque handle and keeps bytes on the Host-local data plane", async () => {
    const { host, provider } = createRuntime();
    const handle = await materializeWritable(host);
    expect(handle).toMatchObject({ resourceRef, consumerAdapterRef: adapterRef, accessMode: "read-write" });
    expect(handle).not.toHaveProperty("bytes");
    expect(handle).not.toHaveProperty("path");
    expect(handle).not.toHaveProperty("url");
    const resolved = await host.resolveMaterialization({ handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority, accessMode: "read" });
    expect(resolved.kind === "bytes-handle" ? new TextDecoder().decode(resolved.bytes) : "").toBe("v1");
    if (resolved.kind === "bytes-handle") resolved.bytes[0] = 0;
    const second = await host.resolveMaterialization({ handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority, accessMode: "read" });
    expect(second.kind === "bytes-handle" ? new TextDecoder().decode(second.bytes) : "").toBe("v1");
    expect(provider.counters().activeMaterializations).toBe(1);
    await host.dispose();
  });

  it("enforces consumer, resource, revision, and access bindings", async () => {
    const { host } = createRuntime();
    const handle = await host.materialize({ ...await Promise.resolve({
      authority, revision: "rev.fake.1", consumerAdapterRef: adapterRef, kind: "bytes-handle" as const,
      accessMode: "read" as const, ownerRef: "owner.1", ttlMs: 1_000
    }) });
    const base = { handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority, accessMode: "read" as const };
    await expect(host.resolveMaterialization({ ...base, authority: { ...authority, actorRef: "actor.other" } })).rejects.toMatchObject({ code: "MATERIALIZATION_AUTHORITY_MISMATCH" });
    await expect(host.resolveMaterialization({ ...base, consumerAdapterRef: "adapter.other" })).rejects.toMatchObject({ code: "MATERIALIZATION_CONSUMER_MISMATCH" });
    await expect(host.resolveMaterialization({ ...base, resourceRef: "resource.other" })).rejects.toMatchObject({ code: "MATERIALIZATION_RESOURCE_MISMATCH" });
    await expect(host.resolveMaterialization({ ...base, revision: "rev.other" })).rejects.toMatchObject({ code: "MATERIALIZATION_REVISION_MISMATCH" });
    await expect(host.resolveMaterialization({ ...base, accessMode: "read-write" })).rejects.toMatchObject({ code: "MATERIALIZATION_ACCESS_DENIED" });
    await host.dispose();
  });

  it("expires, revokes, and disposes owner handles idempotently", async () => {
    let now = 1_000;
    const { host, provider } = createRuntime({ clock: () => now, materializations: { createRef: (() => { let id = 0; return () => `materialization.${++id}`; })() } });
    const first = await materializeWritable(host, "owner.same");
    const second = await materializeWritable(host, "owner.same");
    now = 2_001;
    await expect(host.resolveMaterialization({ handleRef: first.handleRef, resourceRef, revision: first.revision, consumerAdapterRef: adapterRef, authority, accessMode: "read" }))
      .rejects.toMatchObject({ code: "MATERIALIZATION_EXPIRED" });
    await host.revokeMaterialization(second.handleRef);
    await host.revokeMaterialization(second.handleRef);
    await host.disposeOwner("owner.same");
    expect(host.snapshot().materializations).toBe(0);
    expect(provider.counters()).toMatchObject({ activeMaterializations: 0, disposedMaterializations: 2 });
    await host.dispose();
  });

  it("cleans provider output when the provider returns a mismatched kind", async () => {
    let disposed = 0;
    const manager = new MaterializationManager({ clock: () => 1_000, createRef: () => "materialization.bad" });
    const provider: ResourceProvider = {
      providerRef: "provider.bad-kind", generation: 1,
      describe: () => { throw new Error("unused"); },
      materialize: () => ({ data: { kind: "stream-handle", streamRef: "stream.1" }, dispose: () => { disposed++; } })
    };
    await expect(manager.create(provider, {
      authority, revision: "rev.fake.1", consumerAdapterRef: adapterRef, kind: "bytes-handle", accessMode: "read",
      ownerRef: "owner.1", ttlMs: 100
    })).rejects.toMatchObject({ code: "PROVIDER_CONTRACT_VIOLATION" });
    expect(disposed).toBe(1);
    expect(manager.snapshot().materializations).toBe(0);
  });

  it("cleans provider output when public handle validation fails", async () => {
    let disposed = 0;
    const manager = new MaterializationManager({ clock: () => 1_000, createRef: () => "invalid/handle" });
    const provider: ResourceProvider = {
      providerRef: "provider.bad-ref", generation: 1,
      describe: () => { throw new Error("unused"); },
      materialize: () => ({ data: { kind: "bytes-handle", bytes: bytes("x") }, dispose: () => { disposed++; } })
    };
    await expect(manager.create(provider, {
      authority, revision: "rev.fake.1", consumerAdapterRef: adapterRef, kind: "bytes-handle", accessMode: "read",
      ownerRef: "owner.1", ttlMs: 100
    })).rejects.toThrow(/INVALID_RESOURCE_CONTRACT/u);
    expect(disposed).toBe(1);
    expect(manager.snapshot().materializations).toBe(0);
  });

  it("cleans a colliding handle while preserving the first owner", async () => {
    const provider = new FakeResourceProvider("provider.collision", 1, [{ resourceRef, displayName: "x", bytes: bytes("x") }]);
    const manager = new MaterializationManager({ clock: () => 1_000, createRef: () => "materialization.same" });
    const request = {
      authority, revision: "rev.fake.1", consumerAdapterRef: adapterRef, kind: "bytes-handle" as const,
      accessMode: "read" as const, ownerRef: "owner.1", ttlMs: 100
    };
    await manager.create(provider, request);
    await expect(manager.create(provider, { ...request, ownerRef: "owner.2" }))
      .rejects.toMatchObject({ code: "PROVIDER_CONTRACT_VIOLATION" });
    expect(manager.snapshot().materializations).toBe(1);
    expect(provider.counters()).toMatchObject({ activeMaterializations: 1, disposedMaterializations: 1 });
    await manager.dispose();
    expect(provider.counters()).toMatchObject({ activeMaterializations: 0, disposedMaterializations: 2 });
  });

  it("cleans late provider output when shutdown wins the create race", async () => {
    let release!: (value: Awaited<ReturnType<ResourceProvider["materialize"]>>) => void;
    let disposed = 0;
    const pending = new Promise<Awaited<ReturnType<ResourceProvider["materialize"]>>>(resolve => { release = resolve; });
    const manager = new MaterializationManager({ clock: () => 1_000 });
    const provider: ResourceProvider = {
      providerRef: "provider.slow", generation: 1,
      describe: () => { throw new Error("unused"); },
      materialize: () => pending
    };
    const creating = manager.create(provider, {
      authority, revision: "rev.fake.1", consumerAdapterRef: adapterRef, kind: "bytes-handle", accessMode: "read",
      ownerRef: "owner.1", ttlMs: 100
    });
    await manager.dispose();
    release({ data: { kind: "bytes-handle", bytes: bytes("late") }, dispose: () => { disposed++; } });
    await expect(creating).rejects.toMatchObject({ code: "HOST_DISPOSED" });
    expect(disposed).toBe(1);
    expect(manager.snapshot().materializations).toBe(0);
  });
});

describe("commit and ResourceEvent", () => {
  it("commits changed bytes once and publishes exactly one event", async () => {
    const { host, provider } = createRuntime();
    const handle = await materializeWritable(host);
    const next = bytes("v2");
    await host.writeMaterializedBytes({ handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority }, next);
    const request = commitRequest(handle.handleRef, next);
    const first = await host.commit(request, { authority, consumerAdapterRef: adapterRef });
    const duplicate = await host.commit(request, { authority, consumerAdapterRef: adapterRef });
    expect(first).toEqual(duplicate);
    expect(first).toMatchObject({ result: "committed", newRevision: "rev.fake.2" });
    expect(new TextDecoder().decode(provider.readBytes(resourceRef))).toBe("v2");
    expect(host.subscribe()).toHaveLength(1);
    expect(host.subscribe()[0]).toMatchObject({ kind: "changed", beforeRevision: "rev.fake.1", afterRevision: "rev.fake.2" });
    expect(host.snapshot().commitReceipts).toBe(1);
    await host.dispose();
  });

  it("returns no-change without publishing a false event", async () => {
    const { host } = createRuntime();
    const handle = await materializeWritable(host);
    const receipt = await host.commit(commitRequest(handle.handleRef, bytes("v1")), { authority, consumerAdapterRef: adapterRef });
    expect(receipt).toMatchObject({ result: "no-change", newRevision: "rev.fake.1" });
    expect(host.subscribe()).toHaveLength(0);
    await host.dispose();
  });

  it("returns a stable unsupported receipt for a read-only Provider", async () => {
    const host = new ResourceHost();
    const provider = new FakeResourceProvider("provider.read-only", 1, [{ resourceRef, displayName: "read-only.pdf", bytes: bytes("pdf"), writable: false }]);
    host.registerProvider(provider); host.bindResource(resourceRef, provider.providerRef);
    const request = commitRequest("materialization.not-issued", bytes("pdf"));
    await expect(host.commit(request, { authority, consumerAdapterRef: adapterRef })).resolves.toMatchObject({
      result: "unsupported", errorCode: "SAVE_UNSUPPORTED"
    });
    expect(host.subscribe()).toHaveLength(0);
    await host.dispose();
  });

  it("rejects idempotency-key reuse with different input", async () => {
    const { host } = createRuntime();
    const handle = await materializeWritable(host);
    const next = bytes("v2");
    await host.writeMaterializedBytes({ handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority }, next);
    await host.commit(commitRequest(handle.handleRef, next), { authority, consumerAdapterRef: adapterRef });
    await expect(host.commit(commitRequest(handle.handleRef, next, { commitRef: "commit.2" }), { authority, consumerAdapterRef: adapterRef }))
      .rejects.toMatchObject({ code: "IDEMPOTENCY_CONFLICT" });
    await host.dispose();
  });

  it("returns conflict after an external revision and emits no false change event", async () => {
    const { host, provider } = createRuntime();
    const handle = await materializeWritable(host);
    const next = bytes("local-v2");
    await host.writeMaterializedBytes({ handleRef: handle.handleRef, resourceRef, revision: handle.revision, consumerAdapterRef: adapterRef, authority }, next);
    provider.replaceExternally(resourceRef, bytes("remote-v2"));
    const receipt = await host.commit(commitRequest(handle.handleRef, next), { authority, consumerAdapterRef: adapterRef });
    expect(receipt).toMatchObject({ result: "conflict", currentRevision: "rev.fake.2" });
    expect(host.subscribe()).toHaveLength(0);
    await host.dispose();
  });

  it("allows only one of two concurrent commits from the same base revision", async () => {
    const { host } = createRuntime();
    const firstHandle = await materializeWritable(host, "owner.concurrent.1");
    const secondHandle = await materializeWritable(host, "owner.concurrent.2");
    const firstBytes = bytes("first");
    const secondBytes = bytes("second");
    await host.writeMaterializedBytes({ handleRef: firstHandle.handleRef, resourceRef, revision: firstHandle.revision, consumerAdapterRef: adapterRef, authority }, firstBytes);
    await host.writeMaterializedBytes({ handleRef: secondHandle.handleRef, resourceRef, revision: secondHandle.revision, consumerAdapterRef: adapterRef, authority }, secondBytes);
    const receipts = await Promise.all([
      host.commit(commitRequest(firstHandle.handleRef, firstBytes, { commitRef: "commit.concurrent.1", idempotencyKey: "idem.concurrent.1" }), { authority, consumerAdapterRef: adapterRef }),
      host.commit(commitRequest(secondHandle.handleRef, secondBytes, { commitRef: "commit.concurrent.2", idempotencyKey: "idem.concurrent.2" }), { authority, consumerAdapterRef: adapterRef })
    ]);
    expect(receipts.map(receipt => receipt.result).sort()).toEqual(["committed", "conflict"]);
    expect(host.subscribe()).toHaveLength(1);
    await host.dispose();
  });

  it("rejects a digest that does not match Host-local bytes", async () => {
    const { host } = createRuntime();
    const handle = await materializeWritable(host);
    const request = commitRequest(handle.handleRef, bytes("not-the-handle"));
    await expect(host.commit(request, { authority, consumerAdapterRef: adapterRef })).rejects.toMatchObject({ code: "INVALID_INPUT" });
    await host.dispose();
  });

  it("does not cache a receipt or emit an event when Provider commit throws", async () => {
    const { host, provider } = createRuntime();
    const handle = await materializeWritable(host);
    provider.failNext("commit");
    const request = commitRequest(handle.handleRef, bytes("v1"));
    await expect(host.commit(request, { authority, consumerAdapterRef: adapterRef })).rejects.toThrow("FAKE_COMMIT_FAULT");
    expect(host.snapshot().commitReceipts).toBe(0);
    expect(host.subscribe()).toHaveLength(0);
    await expect(host.commit(request, { authority, consumerAdapterRef: adapterRef })).resolves.toMatchObject({ result: "no-change" });
    await host.dispose();
  });

  it("rejects a commit whose declared content kind differs from its handle", async () => {
    const { host } = createRuntime();
    const handle = await materializeWritable(host);
    const request = {
      ...commitRequest(handle.handleRef, bytes("v1")),
      content: { kind: "working-copy" as const, handleRef: handle.handleRef, digest: digest(bytes("v1")) }
    };
    await expect(host.commit(request, { authority, consumerAdapterRef: adapterRef }))
      .rejects.toMatchObject({ code: "MATERIALIZATION_KIND_UNSUPPORTED" });
    await host.dispose();
  });

  it("expires old event cursors after retention", async () => {
    const { host, provider } = createRuntime({ events: { retention: 1 } });
    for (let index = 0; index < 2; index++) {
      const revision = `rev.fake.${index + 1}`;
      const handle = await host.materialize({ authority, revision, consumerAdapterRef: adapterRef, kind: "bytes-handle", accessMode: "read-write", ownerRef: `owner.${index}`, ttlMs: 1_000 });
      const next = bytes(`v${index + 2}`);
      await host.writeMaterializedBytes({ handleRef: handle.handleRef, resourceRef, revision, consumerAdapterRef: adapterRef, authority }, next);
      await host.commit(commitRequest(handle.handleRef, next, { commitRef: `commit.${index + 1}`, idempotencyKey: `idem.${index + 1}`, expectedRevision: revision }), { authority, consumerAdapterRef: adapterRef });
    }
    expect(host.subscribe()).toHaveLength(1);
    expect(() => host.subscribe("resource-cursor.0")).toThrowError(expect.objectContaining({ code: "CURSOR_EXPIRED" }));
    expect(new TextDecoder().decode(provider.readBytes(resourceRef))).toBe("v3");
    await host.dispose();
  });
});

describe("fault cleanup and host disposal", () => {
  it("does not retain a handle when provider materialization fails", async () => {
    const { host, provider } = createRuntime();
    provider.failNext("materialize");
    await expect(materializeWritable(host)).rejects.toThrow("FAKE_MATERIALIZE_FAULT");
    expect(host.snapshot().materializations).toBe(0);
    await host.dispose();
  });

  it("disposes active handles and providers once, then rejects new work", async () => {
    const { host, provider } = createRuntime();
    await materializeWritable(host);
    await host.dispose();
    await host.dispose();
    expect(host.snapshot()).toMatchObject({ providers: 0, resourceBindings: 0, materializations: 0, commitReceipts: 0, disposed: true });
    expect(provider.counters()).toMatchObject({ activeMaterializations: 0, disposedMaterializations: 1, providerDisposed: true });
    await expect(host.describe(authority)).rejects.toBeInstanceOf(ResourceHostError);
  });

  it("continues reverse cleanup when materialization and provider disposers fail", async () => {
    const host = new ResourceHost();
    const backing = new FakeResourceProvider("provider.faulty-dispose", 1, [{ resourceRef, displayName: "x", bytes: bytes("x") }]);
    let opened = 0;
    let materializationDisposeAttempts = 0;
    let providerDisposeAttempts = 0;
    const provider: ResourceProvider = {
      providerRef: backing.providerRef,
      generation: backing.generation,
      describe: ref => backing.describe(ref),
      materialize: input => {
        const value = backing.materialize(input);
        const number = ++opened;
        return {
          ...value,
          dispose: () => {
            materializationDisposeAttempts++;
            value.dispose();
            if (number === 2) throw new Error("EXPECTED_MATERIALIZATION_DISPOSE_FAILURE");
          }
        };
      },
      dispose: () => {
        providerDisposeAttempts++;
        throw new Error("EXPECTED_PROVIDER_DISPOSE_FAILURE");
      }
    };
    host.registerProvider(provider); host.bindResource(resourceRef, provider.providerRef);
    await materializeWritable(host, "owner.1");
    await materializeWritable(host, "owner.2");
    await expect(host.dispose()).rejects.toBeInstanceOf(AggregateError);
    expect(materializationDisposeAttempts).toBe(2);
    expect(providerDisposeAttempts).toBe(1);
    expect(host.snapshot()).toMatchObject({ providers: 0, resourceBindings: 0, materializations: 0, disposed: true });
  });
});
