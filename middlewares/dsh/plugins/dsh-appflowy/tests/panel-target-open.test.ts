import { EventEmitter } from "node:events";
import { mkdir, mkdtemp, realpath, writeFile } from "node:fs/promises";
import type { IncomingMessage, ServerResponse } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import type { PresentationReceiptV2, PresentationRequestV2 } from "@muse/contract-presentation";
import {
  resetAppliedWorkspaceBinding,
  setAppliedWorkspaceBinding,
  WORKSPACE_PANEL_PATHS,
  type AppliedMount,
  type AppliedWorkspaceBinding
} from "@muse/plugin-appflowy-workspace";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import type { HostResourceLocator, LocateSource, ResourceLocator } from "../src/locator.js";
import { registerWorkspacePanelRoutes, type PanelRouteServer } from "../src/panel-routes.js";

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
  bindingRevision: 5,
  workspaceRef: "workspace.project.1",
  title: "My Workspace",
  mounts,
  failures: [],
  prunedWorkspaceIds: [],
  appliedAt: 1
});

interface Answer {
  readonly status: number;
  readonly body: Record<string, unknown>;
  readonly raw: string;
}

const request = async (
  handler: (req: IncomingMessage, res: ServerResponse) => void | Promise<void>,
  body: unknown
): Promise<Answer> => {
  const req = new EventEmitter() as IncomingMessage;
  Object.assign(req, { method: "POST" });
  let status = 0;
  let raw = "";
  const res = {
    writeHead: (value: number) => { status = value; },
    end: (payload: string) => { raw = payload; }
  } as unknown as ServerResponse;
  const answer = Promise.resolve(handler(req, res));
  req.emit("data", Buffer.from(JSON.stringify(body), "utf8"));
  req.emit("end");
  await answer;
  return { status, raw, body: JSON.parse(raw) as Record<string, unknown> };
};

describe("POST /muse/v1/target.open", () => {
  let root = "";
  let inner = "";
  let outside = "";
  let target = "";
  let handlers: Map<string, (req: IncomingMessage, res: ServerResponse) => void | Promise<void>>;
  let requests: PresentationRequestV2[];
  let calls: { locator: ResourceLocator; source: LocateSource }[];
  let locator: HostResourceLocator;
  let session: Session;

  const serverOf: PanelRouteServer = {
    register: route => {
      handlers.set(route.path, route.handler);
      return () => { handlers.delete(route.path); };
    }
  };

  const register = (withLocator = true): (() => void) => registerWorkspacePanelRoutes(
    serverOf,
    () => undefined,
    () => ({
      openResource: () => ({
        request: async (value: unknown) => {
          const requestValue = value as PresentationRequestV2;
          requests.push(requestValue);
          return {
            protocol: "muse.presentation/receipt/v2",
            receiptRef: `prec.${requestValue.requestRef}`,
            requestRef: requestValue.requestRef,
            attemptRef: `attempt.${requestValue.requestRef}`,
            completedAt: 7,
            traceRef: `trace.${requestValue.requestRef}`,
            result: "opened",
            effectiveMode: "view",
            selectedAdapterRef: "viewer~1.0.0",
            resourceRef: requestValue.resourceRef,
            revision: "revision.1",
            sessionRef: "engine.1",
            surfaceInstanceRef: "surface.1",
            warnings: []
          } as unknown as PresentationReceiptV2;
        }
      }),
      ...(withLocator ? { locate: () => locator } : {}),
      session: (id: string) => (String(session.id) === id ? session : undefined)
    })
  );

  const openHandler = () => {
    const handler = handlers.get(WORKSPACE_PANEL_PATHS.targetOpen);
    if (handler === undefined) throw new Error("target.open handler is not registered");
    return handler;
  };

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-panel-open-")));
    inner = join(root, "mount-one");
    outside = join(root, "outside");
    await mkdir(join(inner, "deliverables"), { recursive: true });
    await mkdir(outside, { recursive: true });
    target = join(inner, "deliverables", "report.md");
    await writeFile(target, "# report\n", "utf8");
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount.one", dshWorkspacePath: inner })]));
    handlers = new Map();
    requests = [];
    calls = [];
    locator = {
      locate: async (value, source) => {
        calls.push({ locator: value, source });
        return { resourceRef: "res.host.minted" };
      }
    };
    session = Session.create(SessionId("session.panel"));
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  it("converts a legacy path into the Host-minted ref and answers one terminal receipt", async () => {
    const dispose = register();
    const answer = await request(openHandler(), { path: target, sessionId: "session.panel" });
    expect(answer.status).toBe(200);
    expect(answer.body).toMatchObject({
      ok: true,
      via: "legacy-path",
      resourceRef: "res.host.minted",
      mountRef: "mount.one",
      receipt: { status: "opened", resourceRef: "res.host.minted" }
    });
    expect(calls[0]?.locator).toEqual({
      mountRef: "mount.one",
      relativePath: "deliverables/report.md",
      disposition: "view"
    });
    expect(requests[0]?.resourceRef).toBe("res.host.minted");
    expect(answer.raw).not.toContain(inner);
    expect(answer.raw).not.toContain("report.md");
    expect(session.events.filter(event => event.type === "muse/resource-discovered")).toHaveLength(1);
    dispose();
  });

  it("surfaces a reason code for a denied path and never mints a ref", async () => {
    const dispose = register();
    const answer = await request(openHandler(), { path: join(outside, "secret.md"), sessionId: "session.panel" });
    expect(answer.status).toBe(403);
    expect(answer.body).toMatchObject({
      ok: false,
      error: "OPEN_DENIED",
      receipt: { status: "rejected", reasonCode: "OPEN_DENIED" }
    });
    expect(requests).toHaveLength(0);
    expect(calls).toHaveLength(0);
    dispose();
  });

  it("reports the missing scope instead of presenting without a Session", async () => {
    const dispose = register();
    const answer = await request(openHandler(), { path: target });
    expect(answer.status).toBe(200);
    expect(answer.body).toMatchObject({
      ok: true,
      receipt: { status: "unsupported", reasonCode: "NO_SESSION_SCOPE" }
    });
    expect(requests).toHaveLength(0);
    dispose();
  });

  it("reports HOST_LOCATOR_UNAVAILABLE instead of forwarding a device path", async () => {
    const dispose = register(false);
    const answer = await request(openHandler(), { path: target, sessionId: "session.panel" });
    expect(answer.status).toBe(200);
    expect(answer.body).toMatchObject({
      ok: false,
      error: "HOST_LOCATOR_UNAVAILABLE",
      receipt: { status: "unsupported", reasonCode: "HOST_LOCATOR_UNAVAILABLE" }
    });
    expect(requests).toHaveLength(0);
    expect(answer.raw).not.toContain(inner);
    dispose();
  });
});
