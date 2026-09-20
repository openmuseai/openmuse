import { mkdtemp, mkdir, readFile, realpath, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  BINDING_PROTOCOL,
  bindingFilePath,
  materializedPathFile,
  parseBinding,
  projectionDirFor,
  sanitizeMountRef
} from "../src/binding.js";
import {
  BindingDocumentError,
  applyBindingFile,
  getAppliedWorkspaceBinding,
  resetAppliedWorkspaceBinding,
  resetLastWorkspaceHint
} from "../src/identity.js";
import { subscribeWorkspaceBindingEvents } from "../src/events.js";
import { materializeMount } from "../src/materialize.js";
import { WORKSPACE_LIST_PROMPT, WORKSPACE_PROJECT_PROMPT, workspaceListPrompt } from "../src/prompt.js";
import { receiptFilePath } from "../src/receipt.js";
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

const bindingDocument = (overrides: Record<string, unknown> = {}): string =>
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
    ],
    ...overrides
  });

describe("binding document contract", () => {
  const previous = snapshotEnv();
  let home = "";

  beforeEach(async () => {
    home = await realpath(await mkdtemp(join(tmpdir(), "muse-binding-home-")));
    process.env.DSH_HOME = home;
    delete process.env.MUSE_APPFLOWY_WORKSPACE_HINT;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE_ROOT;
    delete process.env.MUSE_WORKSPACE_PRUNE_FORCE;
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
  });

  afterEach(() => {
    restoreEnv(previous);
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
  });

  it("derives one locator file name per Mount ref", () => {
    expect(sanitizeMountRef("mount:abc")).toBe("mount_abc");
    expect(sanitizeMountRef("mount/with/slash")).toBe("mount_with_slash");
    expect(sanitizeMountRef("中文 ref")).toBe("ref");
    expect(sanitizeMountRef("")).toBe("mount");
    expect(sanitizeMountRef("..dash-dot_ok")).toBe("..dash-dot_ok");
    expect(sanitizeMountRef("a".repeat(200))).toHaveLength(128);
  });

  it("accepts a two-Mount document and orders Mounts by declaration", () => {
    const parsed = parseBinding(bindingDocument({
      mounts: [
        {
          mountRef: "mount:b",
          displayName: "b",
          providerId: "muse.workspace.local.v1",
          order: 1
        },
        {
          mountRef: "mount:a",
          displayName: "a",
          providerId: "muse.workspace.local.v1",
          order: 0
        }
      ],
      activeMountRef: "mount:b"
    }));
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.binding.mounts.map(mount => mount.mountRef)).toEqual(["mount:a", "mount:b"]);
    expect(parsed.binding.mounts[0]?.materialization.mode).toBe("host-path");
    expect(parsed.binding.activeMountRef).toBe("mount:b");
  });

  it("defaults a non-local Mount to a read-only projection", () => {
    const parsed = parseBinding(bindingDocument({
      activeMountRef: "mount:cloud",
      mounts: [{
        mountRef: "mount:cloud",
        displayName: "Design docs",
        providerId: "muse.workspace.cloud.v1"
      }]
    }));
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    const mount = parsed.binding.mounts[0];
    expect(mount?.providerKind).toBe("cloud");
    expect(mount?.materialization.mode).toBe("read-only-projection");
  });

  it("refuses a document that smuggles a device path", () => {
    const parsed = parseBinding(bindingDocument({
      mounts: [{
        mountRef: "mount:frontend",
        displayName: "frontend",
        providerId: "muse.workspace.local.v1",
        root: "D:\\work\\frontend"
      }]
    }));
    expect(parsed.ok).toBe(false);
    if (parsed.ok) return;
    expect(parsed.errors.join("\n")).toContain("device paths are not allowed");
  });

  it("refuses unknown fields, duplicate refs and an undeclared active Mount", () => {
    const unknownField = parseBinding(bindingDocument({ weird: true }));
    expect(unknownField.ok).toBe(false);
    const duplicates = parseBinding(bindingDocument({
      mounts: [
        { mountRef: "mount:x", displayName: "x", providerId: "muse.workspace.local.v1" },
        { mountRef: "mount:x", displayName: "y", providerId: "muse.workspace.local.v1" }
      ],
      activeMountRef: "mount:x"
    }));
    expect(duplicates.ok).toBe(false);
    const strayActive = parseBinding(bindingDocument({ activeMountRef: "mount:missing" }));
    expect(strayActive.ok).toBe(false);
    const wrongProtocol = parseBinding(bindingDocument({ protocol: "muse.workspace/binding/v0" }));
    expect(wrongProtocol.ok).toBe(false);
    const badJson = parseBinding("{");
    expect(badJson.ok).toBe(false);
  });

  it("materializes a host-path Mount only from the Host locator file", async () => {
    const parsed = parseBinding(bindingDocument());
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    const mount = parsed.binding.mounts[0]!;
    const missing = await materializeMount(mount);
    expect(missing.ok).toBe(false);
    if (missing.ok) return;
    expect(missing.code).toBe("MOUNT_LOCATOR_MISSING");

    await writeLocator(mount.mountRef, "relative/dir");
    const relative = await materializeMount(mount);
    expect(relative.ok).toBe(false);
    if (relative.ok) return;
    expect(relative.code).toBe("MOUNT_LOCATOR_NOT_ABSOLUTE");

    await writeLocator(mount.mountRef, join(home, "nowhere"));
    const absent = await materializeMount(mount);
    expect(absent.ok).toBe(false);
    if (absent.ok) return;
    expect(absent.code).toBe("MOUNT_PATH_MISSING");

    const directory = join(home, "frontend");
    await mkdir(directory, { recursive: true });
    await writeLocator(mount.mountRef, directory);
    const resolved = await materializeMount(mount);
    expect(resolved.ok).toBe(true);
    if (!resolved.ok) return;
    expect(resolved.value.directory).toBe(await realpath(directory));
    expect(resolved.value.managedDirectory).toBe(false);
    expect(resolved.value.readOnly).toBe(false);
  });

  it("materializes an unavailable Provider as a managed read-only projection", async () => {
    const parsed = parseBinding(bindingDocument({
      activeMountRef: "mount:cloud",
      mounts: [{
        mountRef: "mount:cloud",
        displayName: "Design docs",
        providerId: "muse.workspace.cloud.v1"
      }]
    }));
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    const resolved = await materializeMount(parsed.binding.mounts[0]!);
    expect(resolved.ok).toBe(true);
    if (!resolved.ok) return;
    expect(resolved.value.managedDirectory).toBe(true);
    expect(resolved.value.readOnly).toBe(true);
    expect(resolved.value.directory).toBe(await realpath(projectionDirFor("mount:cloud")));
    expect(await readFile(join(resolved.value.directory, "README.md"), "utf8")).toContain("read-only projection");
  });
});

describe("binding application", () => {
  const previous = snapshotEnv();
  let home = "";
  let frontend = "";
  let helix = "";
  let legacyPath = "";

  beforeEach(async () => {
    const root = await realpath(await mkdtemp(join(tmpdir(), "muse-binding-apply-")));
    home = join(root, "dsh");
    frontend = join(root, "frontend");
    helix = join(root, "vendors", "helix");
    legacyPath = join(root, "DSH Office", "Muse", "dsh", "appflowy-workspaces", "917dc134");
    await mkdir(home, { recursive: true });
    await mkdir(frontend, { recursive: true });
    await mkdir(helix, { recursive: true });
    await mkdir(legacyPath, { recursive: true });
    process.env.DSH_HOME = home;
    delete process.env.MUSE_APPFLOWY_WORKSPACE_HINT;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE;
    delete process.env.MUSE_APPFLOWY_DSH_WORKSPACE_ROOT;
    delete process.env.MUSE_WORKSPACE_PRUNE_FORCE;
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
  });

  afterEach(() => {
    restoreEnv(previous);
    resetAppliedWorkspaceBinding();
    resetLastWorkspaceHint();
  });

  const publish = async (document: string): Promise<void> => {
    await mkdir(join(home, "bindings"), { recursive: true });
    await writeFile(bindingFilePath(), document, "utf8");
  };

  it("binds every Mount, puts the active Mount first and publishes a receipt", async () => {
    await writeLocator("mount:frontend", frontend);
    await writeLocator("mount:helix", helix);
    await publish(bindingDocument());
    const userPath = join(home, "self", "work");
    await mkdir(userPath, { recursive: true });
    const registry = fakeRegistry([
      { path: legacyPath, title: "My Workspace" },
      { path: await realpath(userPath), title: "self", sessionIds: ["session-1"] }
    ]);

    const applied = await applyBindingFile(registry);
    expect(applied).toBeDefined();
    expect(applied?.mounts.map(mount => mount.title)).toEqual(["helix", "frontend"]);
    expect(applied?.mounts.map(mount => mount.dshWorkspacePath)).toEqual([helix, frontend]);
    expect(applied?.activeMountRef).toBe("mount:helix");
    expect(registry.list().map(workspace => workspace.path)).toEqual([
      helix,
      frontend,
      await realpath(userPath)
    ]);
    expect(registry.removedIds).toHaveLength(1);
    expect(registry.list().some(workspace => workspace.path === legacyPath)).toBe(false);

    const receipt = JSON.parse(await readFile(receiptFilePath(), "utf8")) as {
      protocol: string;
      bindingRevision: number;
      mounts: { mountRef: string; state: string; dshWorkspaceId?: string }[];
      prunedWorkspaceIds: string[];
    };
    expect(receipt.protocol).toBe("muse.workspace/binding-receipt/v1");
    expect(receipt.bindingRevision).toBe(7);
    expect(receipt.mounts.map(mount => mount.mountRef)).toEqual(["mount:helix", "mount:frontend"]);
    expect(receipt.mounts.every(mount => mount.state === "bound" && mount.dshWorkspaceId !== undefined)).toBe(true);
    expect(receipt.prunedWorkspaceIds).toEqual(["ws-seed-1"]);
    expect(workspaceListPrompt(getAppliedWorkspaceBinding())).toBe(WORKSPACE_PROJECT_PROMPT);
  });

  it("re-applying the same revision is idempotent", async () => {
    await writeLocator("mount:frontend", frontend);
    await writeLocator("mount:helix", helix);
    await publish(bindingDocument());
    const registry = fakeRegistry();
    const first = await applyBindingFile(registry);
    const created = [...registry.createdIds];
    const second = await applyBindingFile(registry);
    expect(second).toBe(first);
    expect(registry.createdIds).toEqual(created);
    expect(registry.list()).toHaveLength(2);
  });

  it("skips a duplicate watcher trigger but retries once a locator appears", async () => {
    await writeLocator("mount:frontend", frontend);
    await publish(bindingDocument());
    const registry = fakeRegistry();
    const events: string[] = [];
    const stop = subscribeWorkspaceBindingEvents(event => events.push(event.event));

    const first = await applyBindingFile(registry);
    expect(first?.failures.map(failure => failure.mountRef)).toEqual(["mount:helix"]);
    expect(events).toEqual(["mount.unavailable", "binding.applied"]);

    // The watcher fires twice for one publish: identical inputs must not re-apply.
    events.length = 0;
    const created = [...registry.createdIds];
    const duplicate = await applyBindingFile(registry);
    expect(duplicate).toBe(first);
    expect(registry.createdIds).toEqual(created);
    expect(events).toEqual([]);

    // A repaired locator changes the signature, so the failed Mount retries.
    await writeLocator("mount:helix", helix);
    events.length = 0;
    const retried = await applyBindingFile(registry);
    expect(retried?.failures).toEqual([]);
    expect(retried?.mounts.map(mount => mount.mountRef).sort())
      .toEqual(["mount:frontend", "mount:helix"]);
    expect(events).toEqual(["binding.applied"]);

    // New content under the same revision is a source change, not a duplicate.
    events.length = 0;
    await publish(bindingDocument({ activeMountRef: "mount:frontend" }));
    const republished = await applyBindingFile(registry);
    expect(republished?.activeMountRef).toBe("mount:frontend");
    expect(events).toEqual(["binding.applied"]);
    stop();
  });

  it("keeps binding the reachable Mounts when one Mount is unavailable", async () => {
    await writeLocator("mount:frontend", frontend);
    await publish(bindingDocument());
    const registry = fakeRegistry();
    const applied = await applyBindingFile(registry);
    expect(applied?.mounts.map(mount => mount.mountRef)).toEqual(["mount:frontend"]);
    expect(applied?.failures).toEqual([
      {
        mountRef: "mount:helix",
        displayName: "helix",
        code: "MOUNT_LOCATOR_MISSING",
        message: expect.stringContaining("no Host locator")
      }
    ]);
    const receipt = JSON.parse(await readFile(receiptFilePath(), "utf8")) as {
      mounts: { mountRef: string; state: string; code?: string }[];
    };
    expect(receipt.mounts.map(mount => `${mount.mountRef}:${mount.state}`)).toEqual([
      "mount:frontend:bound",
      "mount:helix:failed"
    ]);
  });

  it("disambiguates duplicate Mount titles within one Project Workspace", async () => {
    await writeLocator("mount:frontend", frontend);
    await writeLocator("mount:helix", helix);
    await publish(bindingDocument({
      mounts: [
        { mountRef: "mount:frontend", displayName: "src", providerId: "muse.workspace.local.v1", order: 0 },
        { mountRef: "mount:helix", displayName: "src", providerId: "muse.workspace.local.v1", order: 1 }
      ],
      activeMountRef: "mount:frontend"
    }));
    const registry = fakeRegistry();
    const applied = await applyBindingFile(registry);
    expect(applied?.mounts.map(mount => mount.title)).toEqual(["src", "My Workspace · src"]);
  });

  it("refuses an invalid document as a whole and reports it in the receipt", async () => {
    await publish(bindingDocument({ mounts: [{ mountRef: "mount:x", displayName: "x", providerId: "muse.workspace.local.v1", path: "D:\\secret" }] }));
    const registry = fakeRegistry();
    await expect(applyBindingFile(registry)).rejects.toBeInstanceOf(BindingDocumentError);
    expect(registry.createdIds).toEqual([]);
    const receipt = JSON.parse(await readFile(receiptFilePath(), "utf8")) as {
      bindingRevision: number;
      documentErrors?: string[];
    };
    expect(receipt.bindingRevision).toBe(-1);
    expect(receipt.documentErrors?.join("\n")).toContain("device paths are not allowed");
    expect(workspaceListPrompt(getAppliedWorkspaceBinding())).toBe(WORKSPACE_LIST_PROMPT);
  });
});
