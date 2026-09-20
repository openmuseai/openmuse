import { mkdir, mkdtemp, readFile, realpath, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { BINDING_PROTOCOL, bindingFilePath, materializedPathFile } from "../src/binding.js";
import {
  encodeWorkspaceBindingSseFrame,
  publishWorkspaceBindingEvent,
  resetWorkspaceBindingEvents,
  subscribeWorkspaceBindingEvents,
  workspaceBindingEventListeners,
  type WorkspaceBindingEvent
} from "../src/events.js";
import {
  applyBindingFile,
  resetAppliedWorkspaceBinding,
  resetLastWorkspaceHint
} from "../src/identity.js";
import {
  ACTIVE_INTENT_PROTOCOL,
  activeMountIntentFilePath,
  activateWorkspaceMount,
  workspaceBindingSnapshot
} from "../src/panel-api.js";
import { fakeRegistry } from "./support/fake-registry.js";

const envKeys = [
  "DSH_HOME",
  "MUSE_APPFLOWY_WORKSPACE_HINT",
  "MUSE_APPFLOWY_DSH_WORKSPACE",
  "MUSE_APPFLOWY_DSH_WORKSPACE_ROOT",
  "MUSE_WORKSPACE_PRUNE_FORCE"
] as const;

const snapshotEnv = (): Record<string, string | undefined> =>
  Object.fromEntries(envKeys.map(key => [key, process.env[key]]));

const restoreEnv = (snapshot: Record<string, string | undefined>): void => {
  for (const key of envKeys) {
    const value = snapshot[key];
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
};

const writeLocator = async (mountRef: string, directory: string): Promise<void> => {
  const target = materializedPathFile(mountRef);
  await mkdir(join(target, ".."), { recursive: true });
  await writeFile(target, `${directory}\n`, "utf8");
};

const bindingDocument = (): string =>
  JSON.stringify({
    protocol: BINDING_PROTOCOL,
    bindingRevision: 7,
    workspaceRef: "917dc134-47af-4756-8101-45396a6e41d1",
    title: "My Workspace",
    activeMountRef: "mount:helix",
    issuedAt: 1789000000000,
    mounts: [
      {
        mountRef: "mount:frontend",
        displayName: "frontend",
        providerId: "muse.workspace.local.v1",
        providerKind: "local",
        order: 0,
        requestedMode: "read-write"
      },
      {
        mountRef: "mount:helix",
        displayName: "helix",
        providerId: "muse.workspace.local.v1",
        providerKind: "local",
        order: 1,
        requestedMode: "read-write"
      }
    ]
  });

describe("panel binding surface", () => {
  const previous = snapshotEnv();
  let home = "";
  let frontendDir = "";
  let helixDir = "";

  const publishDocument = async (): Promise<void> => {
    await mkdir(dirname(bindingFilePath()), { recursive: true });
    await writeFile(bindingFilePath(), bindingDocument(), "utf8");
  };

  beforeEach(async () => {
    home = await realpath(await mkdtemp(join(tmpdir(), "muse-panel-home-")));
    process.env.DSH_HOME = home;
    delete process.env.MUSE_APPFLOWY_WORKSPACE_HINT;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE_ROOT;
    delete process.env.MUSE_WORKSPACE_PRUNE_FORCE;
    frontendDir = join(home, "frontend");
    helixDir = join(home, "helix");
    await mkdir(frontendDir, { recursive: true });
    await mkdir(helixDir, { recursive: true });
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
    resetWorkspaceBindingEvents();
  });

  afterEach(() => {
    restoreEnv(previous);
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
    resetWorkspaceBindingEvents();
  });

  it("answers NO_BINDING before the Host publishes anything", () => {
    expect(workspaceBindingSnapshot()).toEqual({
      ok: false,
      status: 409,
      error: "NO_BINDING"
    });
  });

  it("reports the applied binding without ever leaking a device path", async () => {
    await writeLocator("mount:frontend", frontendDir);
    await writeLocator("mount:helix", helixDir);
    await publishDocument();
    const registry = fakeRegistry();
    const applied = await applyBindingFile(registry);
    expect(applied?.mounts).toHaveLength(2);

    const snapshot = workspaceBindingSnapshot();
    expect(snapshot.ok).toBe(true);
    if (!snapshot.ok) return;
    const body = snapshot.body as Record<string, unknown>;
    expect(body.protocol).toBe("muse.dsh/workspace-binding-panel/v1");
    expect(body.bindingRevision).toBe(7);
    expect(body.activeMountRef).toBe("mount:helix");
    expect(typeof body.appliedAt).toBe("number");
    const mounts = body.mounts as Record<string, unknown>[];
    expect(mounts.map(mount => mount.mountRef)).toEqual(["mount:helix", "mount:frontend"]);
    expect(mounts.every(mount => mount.state === "bound")).toBe(true);
    expect(mounts.every(mount => mount.readOnly === false)).toBe(true);
    expect(mounts.some(mount => mount.dshWorkspaceId === undefined)).toBe(false);

    const serialized = JSON.stringify(snapshot.body);
    expect(serialized).not.toContain(home);
    expect(serialized).not.toContain(frontendDir);
    expect(serialized).not.toContain("dshWorkspacePath");
    expect(serialized).not.toMatch(/"path"/);
  });

  it("reports a Mount whose locator disappeared as failed, not bound", async () => {
    await writeLocator("mount:frontend", frontendDir);
    await publishDocument();
    const registry = fakeRegistry();
    await applyBindingFile(registry);

    const snapshot = workspaceBindingSnapshot();
    expect(snapshot.ok).toBe(true);
    if (!snapshot.ok) return;
    const mounts = (snapshot.body as Record<string, unknown>).mounts as Record<string, unknown>[];
    const helix = mounts.find(mount => mount.mountRef === "mount:helix");
    expect(helix?.state).toBe("failed");
    expect(helix?.code).toBe("MOUNT_LOCATOR_MISSING");
    expect(helix?.readOnly).toBe(true);
  });

  it("rejects an active-Mount switch that cannot be honoured", async () => {
    await writeLocator("mount:frontend", frontendDir);
    await writeLocator("mount:helix", helixDir);
    await publishDocument();
    const registry = fakeRegistry();
    await applyBindingFile(registry);

    expect(await activateWorkspaceMount(registry, "  ")).toEqual({
      ok: false,
      status: 400,
      error: "MOUNT_REF_REQUIRED"
    });
    expect(await activateWorkspaceMount(registry, "mount:unknown")).toEqual({
      ok: false,
      status: 404,
      error: "MOUNT_NOT_IN_BINDING"
    });

    resetAppliedWorkspaceBinding();
    expect(await activateWorkspaceMount(registry, "mount:frontend")).toEqual({
      ok: false,
      status: 409,
      error: "NO_BINDING"
    });
  });

  it("refuses to activate a Mount that failed to materialize", async () => {
    await writeLocator("mount:frontend", frontendDir);
    await publishDocument();
    const registry = fakeRegistry();
    await applyBindingFile(registry);

    expect(await activateWorkspaceMount(registry, "mount:helix")).toEqual({
      ok: false,
      status: 409,
      error: "MOUNT_UNAVAILABLE"
    });
  });

  it("switches the active Mount, reorders the registry and leaves a Host intent", async () => {
    await writeLocator("mount:frontend", frontendDir);
    await writeLocator("mount:helix", helixDir);
    await publishDocument();
    const registry = fakeRegistry([{ path: "C:\\users\\work", title: "work" }]);
    await applyBindingFile(registry);
    const events: WorkspaceBindingEvent[] = [];
    const unsubscribe = subscribeWorkspaceBindingEvents(event => events.push(event));

    const switched = await activateWorkspaceMount(registry, "mount:frontend");
    unsubscribe();
    expect(switched).toEqual({
      ok: true,
      status: 200,
      body: { ok: true, activeMountRef: "mount:frontend", idempotent: false }
    });
    expect(registry.list()[0]?.path).toBe(frontendDir);
    expect(registry.list().map(item => item.path)).toEqual([
      frontendDir,
      helixDir,
      "C:\\users\\work"
    ]);
    expect(events.map(event => event.event)).toContain("mount.activated");

    const intent = JSON.parse(await readFile(activeMountIntentFilePath(), "utf8")) as Record<
      string,
      unknown
    >;
    expect(intent.protocol).toBe(ACTIVE_INTENT_PROTOCOL);
    expect(intent.mountRef).toBe("mount:frontend");
    expect(intent.workspaceRef).toBe("917dc134-47af-4756-8101-45396a6e41d1");
    expect(typeof intent.requestedAt).toBe("number");

    const snapshot = workspaceBindingSnapshot();
    expect(snapshot.ok).toBe(true);
    if (!snapshot.ok) return;
    const body = snapshot.body as Record<string, unknown>;
    expect(body.activeMountRef).toBe("mount:frontend");
    expect((body.mounts as Record<string, unknown>[])[0]?.mountRef).toBe("mount:frontend");

    expect(await activateWorkspaceMount(registry, "mount:frontend")).toEqual({
      ok: true,
      status: 200,
      body: { ok: true, activeMountRef: "mount:frontend", idempotent: true }
    });
  });

  it("publishes binding events for applies and rejections", async () => {
    const events: WorkspaceBindingEvent[] = [];
    const unsubscribe = subscribeWorkspaceBindingEvents(event => events.push(event));
    await writeLocator("mount:frontend", frontendDir);
    await publishDocument();
    await applyBindingFile(fakeRegistry());
    expect(events.map(event => event.event)).toEqual([
      "mount.unavailable",
      "binding.applied"
    ]);

    events.length = 0;
    await writeFile(bindingFilePath(), '{"protocol":"muse.workspace/binding/v1","path":"C:\\\\x"}', "utf8");
    await expect(applyBindingFile(fakeRegistry())).rejects.toThrow(/binding document/i);
    unsubscribe();
    expect(events.map(event => event.event)).toEqual(["binding.rejected"]);
    expect(workspaceBindingEventListeners()).toBe(0);
  });

  it("isolates a throwing subscriber and encodes SSE frames", () => {
    const seen: string[] = [];
    const good = subscribeWorkspaceBindingEvents(event => seen.push(event.event));
    subscribeWorkspaceBindingEvents(() => {
      throw new Error("panel blew up");
    });
    publishWorkspaceBindingEvent("binding.applied", { bindingRevision: 3 });
    good();
    expect(seen).toEqual(["binding.applied"]);
    expect(workspaceBindingEventListeners()).toBe(1);

    expect(
      encodeWorkspaceBindingSseFrame("binding.applied", { bindingRevision: 3 }, 12)
    ).toBe('id: 12\nevent: binding.applied\ndata: {"bindingRevision":3}\n\n');
    expect(encodeWorkspaceBindingSseFrame("ping")).toBe("event: ping\n\n");
  });
});
