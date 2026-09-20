import { describe, expect, it } from "vitest";
import { pruneLegacyWorkspaces } from "../src/prune.js";
import { fakeRegistry } from "./support/fake-registry.js";

const currentRoot = "C:/Users/example/AppData/Roaming/OpenMuse/dsh/appflowy-workspaces";
const legacyPath = "C:/Users/example/AppData/Roaming/DSH Office/Muse/dsh/appflowy-workspaces/917dc134";

describe("legacy workspace cleanup", () => {
  it("removes a record created by a previous DSH home", async () => {
    const registry = fakeRegistry([{ path: legacyPath, title: "My Workspace" }]);
    const result = await pruneLegacyWorkspaces(registry, {
      keepPaths: new Set(),
      currentManagedRoot: currentRoot
    });
    expect(result.removedIds).toEqual(["ws-seed-1"]);
    expect(registry.list()).toHaveLength(0);
  });

  it("never touches the current managed root, bound Mounts or user directories", async () => {
    const currentManaged = `${currentRoot}/default`;
    const userDirectory = "C:/Users/example/Desktop/self/work";
    const registry = fakeRegistry([
      { path: currentManaged, title: "AppFlowy" },
      { path: userDirectory, title: "self", sessionIds: ["session-1"] },
      { path: "D:/work/frontend", title: "frontend" }
    ]);
    const result = await pruneLegacyWorkspaces(registry, {
      keepPaths: new Set(["d:/work/frontend"]),
      currentManagedRoot: currentRoot
    });
    expect(result.candidates).toEqual([]);
    expect(result.removedIds).toEqual([]);
    expect(registry.list()).toHaveLength(3);
  });

  it("reports a legacy record that still owns sessions instead of deleting it", async () => {
    const registry = fakeRegistry([{ path: legacyPath, title: "My Workspace", sessionIds: ["s-1"] }]);
    const reports: string[] = [];
    const kept = await pruneLegacyWorkspaces(registry, {
      keepPaths: new Set(),
      currentManagedRoot: currentRoot,
      log: message => reports.push(message)
    });
    expect(kept.candidates).toEqual([
      {
        id: "ws-seed-1",
        path: legacyPath,
        reason: "legacy-managed-root-with-sessions",
        removed: false
      }
    ]);
    expect(kept.removedIds).toEqual([]);
    expect(registry.list()).toHaveLength(1);

    const forced = await pruneLegacyWorkspaces(registry, {
      keepPaths: new Set(),
      currentManagedRoot: currentRoot,
      force: true
    });
    expect(forced.removedIds).toEqual(["ws-seed-1"]);
    expect(registry.list()).toHaveLength(0);
    expect(reports.length).toBeGreaterThan(0);
  });

  it("tolerates a registry that refuses the removal", async () => {
    const registry = fakeRegistry([{ path: legacyPath, title: "My Workspace" }]);
    registry.delete = async () => {
      throw new Error("AppFlowy workspace cannot be deleted");
    };
    const result = await pruneLegacyWorkspaces(registry, {
      keepPaths: new Set(),
      currentManagedRoot: currentRoot
    });
    expect(result.removedIds).toEqual([]);
    expect(result.candidates[0]?.removed).toBe(false);
  });
});
