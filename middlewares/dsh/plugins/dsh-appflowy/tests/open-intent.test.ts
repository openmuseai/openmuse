import { mkdir, mkdtemp, realpath, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import { recentResourceEvidence } from "@muse/dsh-resource-presentation";
import {
  resetAppliedWorkspaceBinding,
  setAppliedWorkspaceBinding,
  type AppliedMount,
  type AppliedWorkspaceBinding
} from "@muse/plugin-appflowy-workspace";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { ResourceLocateError, type HostResourceLocator, type LocateSource, type ResourceLocator } from "../src/locator.js";
import {
  planOpenIntent,
  presentationRequestOf,
  recordOpenDiscovery,
  terminalStatusOf
} from "../src/open-intent.js";

const mount = (overrides: Partial<AppliedMount> & Pick<AppliedMount, "mountRef" | "dshWorkspacePath">): AppliedMount => ({
  displayName: overrides.mountRef,
  title: overrides.mountRef,
  dshWorkspaceId: `workspace.${overrides.mountRef}`,
  mode: "host-path",
  readOnly: false,
  managedDirectory: false,
  ...overrides
});

const bindingOf = (mounts: readonly AppliedMount[], activeMountRef?: string): AppliedWorkspaceBinding => ({
  protocol: "muse.dsh/workspace-binding/v1",
  bindingRevision: 7,
  workspaceRef: "workspace.project.1",
  title: "My Workspace",
  ...(activeMountRef === undefined ? {} : { activeMountRef }),
  mounts,
  failures: [],
  prunedWorkspaceIds: [],
  appliedAt: 1
});

interface LocatorCall {
  readonly locator: ResourceLocator;
  readonly source: LocateSource;
}

const locatorOf = (
  mint: (call: LocatorCall) => string
): { readonly locator: HostResourceLocator; readonly calls: LocatorCall[] } => {
  const calls: LocatorCall[] = [];
  return {
    calls,
    locator: {
      locate: async (locator, source) => {
        calls.push({ locator, source });
        return { resourceRef: mint({ locator, source }) };
      }
    }
  };
};

const refusingLocator = (reasonCode: string): HostResourceLocator => ({
  locate: async () => {
    throw new ResourceLocateError(reasonCode, "the Host refused to mint a resource reference");
  }
});

describe("panel open intent", () => {
  let root = "";
  let inner = "";
  let outside = "";

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-open-intent-")));
    inner = join(root, "mount-one");
    outside = join(root, "not-a-mount");
    await mkdir(join(inner, "deliverables"), { recursive: true });
    await mkdir(outside, { recursive: true });
    await writeFile(join(inner, "deliverables", "report.md"), "# report\n", "utf8");
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  it("converts a legacy path into a Host-minted opaque ref", async () => {
    const { locator, calls } = locatorOf(() => "res.01HZ8Q");
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md") },
      { locate: () => locator }
    );
    expect(outcome.ok).toBe(true);
    if (!outcome.ok) return;
    expect(outcome.plan).toMatchObject({
      via: "legacy-path",
      entry: "deliverable",
      mountRef: "mount:one",
      resourceRef: "res.01HZ8Q",
      relativePath: "deliverables/report.md"
    });
    expect(calls).toHaveLength(1);
    expect(calls[0]?.locator).toEqual({
      mountRef: "mount:one",
      relativePath: "deliverables/report.md",
      disposition: "view"
    });
    expect(calls[0]?.source.workspaceScopeRef).toBe("workspace.mount:one");
    expect(JSON.stringify(calls[0]?.locator)).not.toContain(inner);
  });

  it("never carries a device path into the presentation request", async () => {
    const { locator } = locatorOf(() => "res.01HZ8Q");
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md") },
      { locate: () => locator }
    );
    if (!outcome.ok) throw new Error(JSON.stringify(outcome));
    const request = presentationRequestOf(outcome.plan, { sessionRef: "session.one" });
    expect(request).toMatchObject({
      protocol: "muse.presentation/request/v2",
      resourceRef: "res.01HZ8Q",
      disposition: "open",
      requestedMode: "view",
      placementHint: "current-window",
      cause: { kind: "user", sessionRef: "session.one" },
      anchorHint: {
        provider: "muse.mount-relative-path/v1",
        value: { mountRef: "mount:one", path: "deliverables/report.md" }
      }
    });
    expect(JSON.stringify(request)).not.toContain(inner);
    expect(JSON.stringify(request)).not.toContain(":\\");
  });

  it("surfaces a readable reason code for a denied path", async () => {
    const { locator } = locatorOf(() => "res.01HZ8Q");
    const outcome = await planOpenIntent(
      { path: join(outside, "report.md") },
      { locate: () => locator }
    );
    expect(outcome).toMatchObject({
      ok: false,
      status: 403,
      error: "OPEN_DENIED",
      receipt: { protocol: "muse.presentation-intent-result/v2", status: "rejected", reasonCode: "OPEN_DENIED" }
    });
  });

  it("refuses to present anything when no locator is composed", async () => {
    const outcome = await planOpenIntent({ path: join(inner, "deliverables", "report.md") });
    expect(outcome).toMatchObject({
      ok: false,
      status: 200,
      error: "HOST_LOCATOR_UNAVAILABLE",
      receipt: { status: "unsupported", reasonCode: "HOST_LOCATOR_UNAVAILABLE" }
    });
  });

  it("keeps the Host locator reason code when minting fails", async () => {
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md") },
      { locate: () => refusingLocator("HOST_LOCATOR_UNAVAILABLE") }
    );
    expect(outcome).toMatchObject({
      ok: false,
      error: "HOST_LOCATOR_UNAVAILABLE",
      receipt: { status: "unsupported", reasonCode: "HOST_LOCATOR_UNAVAILABLE" }
    });
  });

  it("passes an opaque ref through and mints the Mount root for a mountRef", async () => {
    const { locator, calls } = locatorOf(() => "res.root");
    const passthrough = await planOpenIntent(
      { resourceRef: "res.given" },
      { locate: () => locator }
    );
    expect(passthrough.ok && passthrough.plan.resourceRef).toBe("res.given");
    expect(calls).toHaveLength(0);

    const byMount = await planOpenIntent({ mountRef: "mount:one" }, { locate: () => locator });
    expect(byMount.ok && byMount.plan.relativePath).toBe("");
    expect(calls[0]?.locator).toEqual({ mountRef: "mount:one", relativePath: "", disposition: "view" });
  });

  it("refuses a path-shaped resourceRef instead of forwarding it", async () => {
    const { locator, calls } = locatorOf(() => "res.minted");
    const outcome = await planOpenIntent(
      { resourceRef: join(inner, "deliverables", "report.md") },
      { locate: () => locator }
    );
    expect(outcome).toMatchObject({ ok: false, status: 400, error: "RESOURCE_REF_INVALID" });
    expect(calls).toHaveLength(0);
  });

  it("forwards the invocation identity to the ref-minting call", async () => {
    // The Host bridge refuses to mint without a session or agent, so a request
    // that knows who asked must carry that identity into the locate call.
    const { locator, calls } = locatorOf(() => "res.identity");
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md") },
      {
        locate: () => locator,
        identity: { sessionId: "session.one", turn: 3, step: 2, toolCallId: "call.one" }
      }
    );
    expect(outcome.ok).toBe(true);
    expect(calls).toHaveLength(1);
    expect(calls[0]?.source).toMatchObject({
      sessionId: "session.one",
      turn: 3,
      step: 2,
      toolCallId: "call.one",
      workspaceScopeRef: "workspace.mount:one"
    });
  });

  it("forwards an agent identity when no session is addressable", async () => {
    const { locator, calls } = locatorOf(() => "res.agent");
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md") },
      { locate: () => locator, identity: { agentId: "agent.one" } }
    );
    expect(outcome.ok).toBe(true);
    expect(calls[0]?.source.agentId).toBe("agent.one");
    expect(calls[0]?.source.sessionId).toBeUndefined();
  });

  it("records discovery evidence for the presented resource", async () => {
    const { locator } = locatorOf(() => "res.01HZ8Q");
    const outcome = await planOpenIntent(
      { path: join(inner, "deliverables", "report.md"), entry: "mention" },
      { locate: () => locator }
    );
    if (!outcome.ok) throw new Error(JSON.stringify(outcome));
    const session = Session.create(SessionId("session.one"));
    recordOpenDiscovery(session, outcome.plan);
    expect(recentResourceEvidence(session, "res.01HZ8Q", { maxAgeMs: 60_000, maxEventDistance: 32 }))
      .toMatchObject({ resourceRef: "res.01HZ8Q", source: "mention" });
  });
});

describe("presentation answers", () => {
  it("maps the bridge answer and the v2 receipt onto terminal statuses", () => {
    expect(terminalStatusOf({ result: "opened", reasonCodes: [] }))
      .toEqual({ status: "opened", reasonCode: undefined });
    expect(terminalStatusOf({ result: "unsupported", reasonCodes: ["NO_SESSION_SCOPE"] }))
      .toEqual({ status: "unsupported", reasonCode: "NO_SESSION_SCOPE" });
    expect(terminalStatusOf({
      protocol: "muse.presentation/receipt/v2",
      result: "failed",
      errorCode: "PRESENTATION_REJECTED"
    })).toEqual({ status: "failed", reasonCode: "PRESENTATION_REJECTED" });
    expect(terminalStatusOf({ protocol: "muse.presentation/receipt/v2", result: "focused" }))
      .toEqual({ status: "focused", reasonCode: undefined });
    expect(terminalStatusOf(undefined)).toEqual({ status: "failed", reasonCode: "NO_RECEIPT" });
  });
});
