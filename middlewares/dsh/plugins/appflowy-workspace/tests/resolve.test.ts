import { mkdtemp, mkdir, realpath } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  resetAppliedWorkspaceBinding,
  setAppliedWorkspaceBinding,
  type AppliedMount,
  type AppliedWorkspaceBinding
} from "../src/identity.js";
import { resolveWithinBinding } from "../src/resolve.js";

const mount = (overrides: Partial<AppliedMount> & Pick<AppliedMount, "mountRef" | "dshWorkspacePath">): AppliedMount => ({
  displayName: overrides.mountRef,
  title: overrides.mountRef,
  dshWorkspaceId: `workspace.${overrides.mountRef}`,
  mode: "host-path",
  readOnly: false,
  managedDirectory: false,
  ...overrides
});

const bindingOf = (
  mounts: readonly AppliedMount[],
  activeMountRef?: string
): AppliedWorkspaceBinding => ({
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

describe("resolveWithinBinding", () => {
  let root = "";
  let inner = "";
  let sibling = "";

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-resolve-")));
    inner = join(root, "mount-one");
    sibling = join(root, "mount-one-extra");
    await mkdir(join(inner, "docs"), { recursive: true });
    await mkdir(join(sibling, "docs"), { recursive: true });
    await mkdir(join(root, "mount-two"), { recursive: true });
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  it("reports NO_BINDING when no binding is applied", async () => {
    expect(await resolveWithinBinding({ path: inner })).toMatchObject({
      ok: false,
      status: 409,
      code: "NO_BINDING"
    });
  });

  it("resolves a legacy path inside a Mount and audits the adapter", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    const access = await resolveWithinBinding({ path: join(inner, "docs", "30-view.md") });
    expect(access).toMatchObject({
      ok: true,
      via: "legacy-path",
      audit: "resolve.legacy",
      disposition: "view"
    });
    if (access.ok) expect(access.mount.mountRef).toBe("mount:one");
  });

  it("resolves a shared-name sibling by containment, not by prefix", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    const access = await resolveWithinBinding({ path: join(sibling, "docs", "30-view.md") });
    expect(access).toMatchObject({ ok: false, status: 403, code: "OPEN_DENIED" });
  });

  it("resolves a relative path against the active Mount", async () => {
    setAppliedWorkspaceBinding(bindingOf([
      mount({ mountRef: "mount:one", dshWorkspacePath: inner }),
      mount({ mountRef: "mount:two", dshWorkspacePath: join(root, "mount-two") })
    ], "mount:two"));
    const access = await resolveWithinBinding({ path: "src/main.rs" });
    expect(access).toMatchObject({ ok: true, via: "legacy-path" });
    if (access.ok) expect(access.mount.mountRef).toBe("mount:two");
  });

  it("opens a file of a second Mount with the longest root winning", async () => {
    setAppliedWorkspaceBinding(bindingOf([
      mount({ mountRef: "mount:short", dshWorkspacePath: root }),
      mount({ mountRef: "mount:long", dshWorkspacePath: inner })
    ], "mount:short"));
    const access = await resolveWithinBinding({ path: join(inner, "docs", "30-view.md") });
    expect(access).toMatchObject({ ok: true });
    if (access.ok) expect(access.mount.mountRef).toBe("mount:long");
  });

  it("rejects a path-shaped resourceRef instead of treating it as identity", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    expect(await resolveWithinBinding({ resourceRef: "docs/30-view.md" })).toMatchObject({
      ok: false,
      status: 400,
      code: "RESOURCE_REF_INVALID"
    });
  });

  it("dispatches an opaque resourceRef under the active Mount", async () => {
    setAppliedWorkspaceBinding(bindingOf([
      mount({ mountRef: "mount:one", dshWorkspacePath: inner }),
      mount({ mountRef: "mount:two", dshWorkspacePath: join(root, "mount-two") })
    ], "mount:two"));
    const access = await resolveWithinBinding({ resourceRef: "res_7a1b2c3d4e5f6071" });
    expect(access).toMatchObject({ ok: true, via: "resource-ref", disposition: "view" });
    if (access.ok) expect(access.mount.mountRef).toBe("mount:two");
  });

  it("selects a Mount scope by mountRef and rejects an unknown one", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    expect(await resolveWithinBinding({ mountRef: "mount:one" })).toMatchObject({ ok: true, via: "mount-ref" });
    expect(await resolveWithinBinding({ mountRef: "mount:ghost" })).toMatchObject({
      ok: false,
      status: 404,
      code: "MOUNT_NOT_IN_BINDING"
    });
  });

  it("denies an edit disposition on a read-only Mount but allows viewing it", async () => {
    setAppliedWorkspaceBinding(bindingOf([
      mount({ mountRef: "mount:one", dshWorkspacePath: inner, readOnly: true })
    ]));
    expect(await resolveWithinBinding({ path: join(inner, "docs"), disposition: "edit" })).toMatchObject({
      ok: false,
      status: 403,
      code: "MOUNT_READ_ONLY"
    });
    expect(await resolveWithinBinding({ path: join(inner, "docs"), disposition: "view" })).toMatchObject({
      ok: true,
      disposition: "view"
    });
  });

  it("requires one of resourceRef, mountRef or path", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    expect(await resolveWithinBinding({})).toMatchObject({ ok: false, status: 400, code: "PATH_REQUIRED" });
  });

  it("never returns a device path in the grant", async () => {
    setAppliedWorkspaceBinding(bindingOf([mount({ mountRef: "mount:one", dshWorkspacePath: inner })]));
    const access = await resolveWithinBinding({ path: join(inner, "docs") });
    if (!access.ok) throw new Error("expected a grant");
    const serialized = JSON.stringify({ ...access, entryPath: undefined });
    expect(serialized).not.toContain(inner);
  });
});
