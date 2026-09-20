import { mkdir, mkdtemp, realpath, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Context } from "@deepseek-ai/cordis";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import type { PresentationReceiptV2, PresentationRequestV2 } from "@muse/contract-presentation";
import { OpenResourceService } from "@muse/dsh-resource-presentation";
import {
  resetAppliedWorkspaceBinding,
  setAppliedWorkspaceBinding,
  type AppliedMount,
  type AppliedWorkspaceBinding
} from "@muse/plugin-appflowy-workspace";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { HostResourceLocator, LocateSource, ResourceLocator } from "../src/locator.js";
import {
  apply as applyOpener,
  name as openerName,
  inject as openerInject,
  selectOpenSession,
  type UiResourceOpenConsumer
} from "../src/opener.js";

const mount = (overrides: Partial<AppliedMount> & Pick<AppliedMount, "mountRef" | "dshWorkspacePath">): AppliedMount => ({
  displayName: overrides.mountRef,
  title: overrides.mountRef,
  dshWorkspaceId: `workspace.${overrides.mountRef}`,
  mode: "host-path",
  readOnly: false,
  managedDirectory: false,
  ...overrides
});

const bindingOf = (mounts: readonly AppliedMount[]): AppliedWorkspaceBinding => ({
  protocol: "muse.dsh/workspace-binding/v1",
  bindingRevision: 3,
  workspaceRef: "workspace.project.1",
  title: "My Workspace",
  mounts,
  failures: [],
  prunedWorkspaceIds: [],
  appliedAt: 1
});

const receiptOf = (
  request: PresentationRequestV2,
  result: "opened" | "unsupported" | "failed"
): PresentationReceiptV2 => {
  const base = {
    protocol: "muse.presentation/receipt/v2",
    receiptRef: `prec.${request.requestRef}`,
    requestRef: request.requestRef,
    attemptRef: `attempt.${request.requestRef}`,
    completedAt: 43,
    traceRef: `trace.${request.requestRef}`,
    result
  };
  return (result === "opened"
    ? {
      ...base,
      effectiveMode: "view",
      selectedAdapterRef: "viewer~1.0.0",
      resourceRef: request.resourceRef,
      revision: "revision.1",
      sessionRef: "engine.1",
      surfaceInstanceRef: "surface.1",
      warnings: []
    }
    : { ...base, errorCode: "HOST_WINDOW_UNAVAILABLE", retryable: false }) as PresentationReceiptV2;
};

class FakePresentationProvider extends OpenResourceService {
  readonly requests: PresentationRequestV2[] = [];
  readonly sources: unknown[] = [];
  constructor(ctx: Context, private readonly result: "opened" | "unsupported" | "failed" = "opened") {
    super(ctx);
  }
  request(request: PresentationRequestV2, source?: unknown): Promise<PresentationReceiptV2> {
    this.requests.push(request);
    this.sources.push(source);
    return Promise.resolve(receiptOf(request, this.result));
  }
  status(): Promise<never> { return Promise.reject(new Error("unused")); }
  cancel(): Promise<never> { return Promise.reject(new Error("unused")); }
}

const sessionAt = (id: string, cwd: string): Session => Session.create(SessionId(id), undefined, {
  version: 0,
  id: SessionId(id),
  createdAt: 1,
  cwd
});

describe("Muse path opener", () => {
  let root = "";
  let inner = "";
  let outside = "";
  let target = "";
  let nativeOpenPath: (path: string, signal: AbortSignal) => Promise<void>;
  let controller: { openPath?: (path: string, signal: AbortSignal) => Promise<void>; canOpenPath?: () => boolean };
  let calls: { locator: ResourceLocator; source: LocateSource }[];
  let locator: HostResourceLocator;

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-opener-")));
    inner = join(root, "mount-one");
    outside = join(root, "outside");
    await mkdir(join(inner, "deliverables"), { recursive: true });
    await mkdir(outside, { recursive: true });
    target = join(inner, "deliverables", "report.md");
    await writeFile(target, "# report\n", "utf8");
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount.one", dshWorkspacePath: inner })]));
    nativeOpenPath = vi.fn(async () => {});
    controller = { openPath: nativeOpenPath, canOpenPath: () => false };
    calls = [];
    locator = {
      locate: async (value, source) => {
        calls.push({ locator: value, source });
        return { resourceRef: "res.host.minted" };
      }
    };
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  const bootOpener = async (
    sessions: readonly Session[],
    result: "opened" | "unsupported" | "failed" = "opened"
  ): Promise<{ ctx: Context; provider: FakePresentationProvider; consumer: UiResourceOpenConsumer }> => {
    const ctx = new Context();
    const provider = new FakePresentationProvider(ctx, result);
    const { ResourceOpenClient } = await import("@muse/dsh-client-ui-resource-open");
    const client = new ResourceOpenClient(ctx, { requestRefFactory: () => "preq.test" as never });
    ctx.provide("sessionController", controller as never);
    ctx.provide("sessions", { list: () => [...sessions], get: (id: string) => sessions.find(s => s.id === id) } as never);
    ctx.provide("resourceLocator", locator as never);
    applyOpener(ctx);
    // Assigning without a cast: the composed UI consumer really satisfies the
    // opener's projection, so a signature drift fails this suite to compile.
    const consumer: UiResourceOpenConsumer = client;
    return { ctx, provider, consumer };
  };

  it("exposes the Loader entry the patch row names", async () => {
    const entry = await import("@muse/dsh-appflowy/opener");
    expect(entry.name).toBe("muse-appflowy-opener");
    expect([...entry.inject]).toEqual(["sessionController", "sessions", "museHost"]);
    expect(typeof entry.apply).toBe("function");
    expect("default" in entry).toBe(false);
  });

  it("replaces the Session Controller opener internals exactly once", async () => {    const { ctx } = await bootOpener([sessionAt("session.one", inner)]);
    expect(openerName).toBe("muse-appflowy-opener");
    expect(openerInject).toEqual(["sessionController", "sessions", "museHost"]);
    expect(controller.openPath).not.toBe(nativeOpenPath);
    expect(controller.canOpenPath?.()).toBe(true);
    await ctx.fiber.dispose();
    expect(controller.openPath).toBe(nativeOpenPath);
    expect(controller.canOpenPath?.()).toBe(false);
  });

  it("opens a clicked path through the real UI consumer and the provider", async () => {
    const session = sessionAt("session.one", inner);
    const { ctx, provider } = await bootOpener([session]);
    await controller.openPath?.(target, new AbortController().signal);
    expect(calls[0]?.locator).toEqual({
      mountRef: "mount.one",
      relativePath: "deliverables/report.md",
      disposition: "view"
    });
    expect(provider.requests).toHaveLength(1);
    const request = provider.requests[0];
    expect(request).toMatchObject({
      protocol: "muse.presentation/request/v2",
      resourceRef: "res.host.minted",
      disposition: "open",
      requestedMode: "view",
      cause: { kind: "dsh-deliverable", sessionRef: "session.one" }
    });
    expect(JSON.stringify(request)).not.toContain(inner);
    expect(JSON.stringify(provider.sources)).not.toContain(target);
    expect(session.events.map(event => event.type)).toEqual([
      "muse/resource-discovered",
      "muse/presentation-requested",
      "muse/presentation-terminal"
    ]);
    await ctx.fiber.dispose();
  });

  it("surfaces the reason code when the Host does not present the resource", async () => {
    const { ctx } = await bootOpener([sessionAt("session.one", inner)], "unsupported");
    await expect(controller.openPath?.(target, new AbortController().signal))
      .rejects.toThrow(/^HOST_WINDOW_UNAVAILABLE: /u);
    await ctx.fiber.dispose();
  });

  it("surfaces a readable code for a path outside the binding instead of opening it natively", async () => {
    const { ctx, provider } = await bootOpener([sessionAt("session.one", inner)]);
    await expect(controller.openPath?.(join(outside, "secret.md"), new AbortController().signal))
      .rejects.toThrow(/^OPEN_DENIED: /u);
    expect(provider.requests).toHaveLength(0);
    await ctx.fiber.dispose();
  });

  it("reports when no live Session can scope the presentation", async () => {
    const { ctx } = await bootOpener([]);
    await expect(controller.openPath?.(target, new AbortController().signal))
      .rejects.toThrow(/^NO_SESSION_SCOPE: /u);
    await ctx.fiber.dispose();
  });

  it("prefers the Session whose workspace holds the target", () => {
    const inWorkspace = sessionAt("session.inner", inner);
    const elsewhere = sessionAt("session.other", join(root, "other"));
    expect(selectOpenSession({ list: () => [elsewhere, inWorkspace], get: () => undefined }, inner)?.id)
      .toBe(inWorkspace.id);
    expect(selectOpenSession({ list: () => [elsewhere], get: () => undefined }, inner)?.id)
      .toBe(elsewhere.id);
  });
});
