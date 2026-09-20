import { Context } from "@deepseek-ai/cordis";
import { describe, expect, it } from "vitest";
import {
  createHostResourceLocator,
  isLocatableResource,
  ResourceLocateError
} from "../src/locator.js";

const descriptor = {
  descriptorId: "desc.locator",
  revision: "rev.1",
  familyId: "muse.resource-locator",
  contractVersion: { major: 1, minor: 0 },
  providerInstanceId: "provider.muse",
  operations: [{
    operationId: "resource.locator.resolve",
    effect: "read",
    inputSchema: { sha256: "input" },
    outputSchema: { sha256: "output" },
    cancellable: true,
    idempotency: "none"
  }],
  events: []
} as never;

const hello = {
  hostGeneration: "generation.1",
  limits: { maxDiscoverDescriptors: 8 }
} as never;

const binding = {
  bindingId: "binding.1",
  descriptorId: "desc.locator",
  descriptorRevision: "rev.1",
  providerInstanceId: "provider.muse",
  hostGeneration: "generation.1",
  scopeRef: "scope.1",
  expiresAt: Date.now() + 60_000,
  operations: [{ operationId: "resource.locator.resolve" }]
} as never;

interface Recorder {
  readonly requests: { kind: string; payload: Record<string, unknown> }[];
  readonly invocations: Record<string, unknown>[];
}

const hostOf = (
  options: {
    readonly descriptors?: readonly unknown[];
    readonly answer?: unknown;
  } = {}
): { readonly host: unknown; readonly recorder: Recorder } => {
  const recorder: Recorder = { requests: [], invocations: [] };
  const host = {
    snapshot: () => ({}),
    connect: async () => ({ hello }),
    close: async () => {},
    request: async (kind: string, payload: Record<string, unknown>) => {
      recorder.requests.push({ kind, payload });
      if (kind === "discover.request") {
        return {
          kind: "discover.response",
          payload: {
            ok: true,
            value: { registryRevision: "registry.1", descriptors: options.descriptors ?? [descriptor] }
          }
        };
      }
      if (kind === "bind.request") {
        return { kind: "bind.response", payload: { ok: true, value: binding } };
      }
      return { kind: "unknown.response", payload: { ok: true, value: {} } };
    },
    invoke: async (payload: Record<string, unknown>) => {
      recorder.invocations.push(payload);
      return options.answer ?? { ok: true, value: { resourceRef: "res.host.minted" } };
    }
  };
  return { host, recorder };
};

const ctxWithHost = (host: unknown): Context => {
  const ctx = new Context();
  ctx.provide("museHost", host as never);
  return ctx;
};

const source = { workspaceScopeRef: "workspace.mount.one", signal: new AbortController().signal };

describe("Host resource locator", () => {
  it("mints an opaque reference from a mount-relative locator", async () => {
    const { host, recorder } = hostOf();
    const locator = createHostResourceLocator(ctxWithHost(host));
    const located = await locator.locate(
      { mountRef: "mount.one", relativePath: "deliverables/report.md", disposition: "view" },
      source
    );
    expect(located).toEqual({ resourceRef: "res.host.minted" });
    expect(recorder.requests.map(entry => entry.kind)).toEqual(["discover.request", "bind.request"]);
    expect(recorder.requests[0]?.payload).toMatchObject({ families: ["muse.resource-locator"] });
    expect(recorder.requests[1]?.payload).toMatchObject({
      descriptorId: "desc.locator",
      descriptorRevision: "rev.1",
      operationIds: ["resource.locator.resolve"]
    });
    expect(recorder.invocations[0]).toMatchObject({
      operationId: "resource.locator.resolve",
      input: { mountRef: "mount.one", relativePath: "deliverables/report.md", disposition: "view" }
    });
    expect(JSON.stringify(recorder.invocations)).not.toContain(":\\");
  });

  it("reuses one binding across locators in the same scope", async () => {
    const { host, recorder } = hostOf();
    const locator = createHostResourceLocator(ctxWithHost(host));
    await locator.locate({ mountRef: "mount.one", relativePath: "" }, source);
    await locator.locate({ mountRef: "mount.one", relativePath: "a.md" }, source);
    expect(recorder.requests).toHaveLength(2);
    expect(recorder.invocations).toHaveLength(2);
  });

  it("reports HOST_LOCATOR_UNAVAILABLE when the family is not advertised", async () => {
    const { host } = hostOf({ descriptors: [] });
    const locator = createHostResourceLocator(ctxWithHost(host));
    await expect(locator.locate({ mountRef: "mount.one", relativePath: "" }, source))
      .rejects.toThrow(/HOST_LOCATOR_UNAVAILABLE/u);
  });

  it("reports HOST_UNAVAILABLE when the bridge is not composed", async () => {
    const locator = createHostResourceLocator(new Context());
    await expect(locator.locate({ mountRef: "mount.one", relativePath: "" }, source))
      .rejects.toThrow(/HOST_UNAVAILABLE/u);
  });

  it("propagates a Host refusal code and refuses a non-opaque answer", async () => {
    const refusal = hostOf({ answer: { ok: false, error: { code: "MOUNT_READ_ONLY", message: "read-only mount" } } });
    const locator = createHostResourceLocator(ctxWithHost(refusal.host));
    await expect(locator.locate({ mountRef: "mount.one", relativePath: "" }, source))
      .rejects.toThrow(/MOUNT_READ_ONLY/u);

    const pathAnswer = hostOf({ answer: { ok: true, value: { resourceRef: "C:\\work\\report.md" } } });
    const other = createHostResourceLocator(ctxWithHost(pathAnswer.host));
    const failure = await other.locate({ mountRef: "mount.one", relativePath: "" }, source).catch(error => error);
    expect(failure).toBeInstanceOf(ResourceLocateError);
    expect((failure as ResourceLocateError).reasonCode).toBe("HOST_LOCATOR_INVALID");
  });

  it("refuses a device path before the Host is called", async () => {
    const { host, recorder } = hostOf();
    const locator = createHostResourceLocator(ctxWithHost(host));
    await expect(locator.locate({ mountRef: "mount.one", relativePath: "C:\\work\\report.md" }, source))
      .rejects.toThrow(/RESOURCE_LOCATOR_INVALID/u);
    expect(recorder.invocations).toHaveLength(0);
    expect(isLocatableResource({ mountRef: "mount.one", relativePath: "../escape.md" })).toBe(false);
    expect(isLocatableResource({ mountRef: "", relativePath: "" })).toBe(false);
    expect(isLocatableResource({ mountRef: "mount.one", relativePath: "deliverables/report.md" })).toBe(true);
  });
});
