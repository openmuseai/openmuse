import { mkdtemp, mkdir, realpath, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Context } from "@deepseek-ai/cordis";
import type { PreToolDecision, ToolExecution } from "@deepseek-ai/dsh-tools";
import {
  resetAppliedWorkspaceBinding,
  setAppliedWorkspaceBinding,
  type AppliedMount,
  type AppliedWorkspaceBinding
} from "../src/identity.js";
import {
  applyReadOnlyRootsGuard,
  readOnlyRootOf,
  writeTargetOf,
  type CanonicalFs
} from "../src/readonly-tools.js";

const mountOf = (mountRef: string, path: string, readOnly: boolean): AppliedMount => ({
  mountRef,
  displayName: mountRef,
  title: mountRef,
  dshWorkspaceId: `workspace.${mountRef}`,
  dshWorkspacePath: path,
  mode: "host-path",
  readOnly,
  managedDirectory: false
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

const execution = (name: string, args: Record<string, unknown>, cwd?: string): ToolExecution =>
  ({ name, arguments: args, agent: { session: { header: { cwd } } } }) as unknown as ToolExecution;

/** Capture the registered pipeline listener and expose the optional services. */
const harness = (services: Record<string, unknown> = {}) => {
  const listeners: Array<(exec: ToolExecution, next: () => Promise<PreToolDecision>) => Promise<PreToolDecision>> = [];
  const ctx = {
    on: (_name: string, listener: never) => {
      listeners.push(listener);
      return () => undefined;
    },
    get: (name: string) => services[name]
  } as unknown as Context;
  applyReadOnlyRootsGuard(ctx);
  const decide = async (exec: ToolExecution): Promise<PreToolDecision> => {
    const listener = listeners[0];
    if (listener === undefined) throw new Error("guard was not registered");
    return listener(exec, async () => ({ kind: "allow" }));
  };
  return { decide, listeners };
};

describe("writeTargetOf", () => {
  it("reads the path argument of each fs-mutating tool only", () => {
    expect(writeTargetOf(execution("write", { file_path: "a.md" }))).toBe("a.md");
    expect(writeTargetOf(execution("edit", { file_path: "b.md" }))).toBe("b.md");
    expect(writeTargetOf(execution("str_replace_editor", { command: "insert", path: "c.md" }))).toBe("c.md");
    expect(writeTargetOf(execution("str_replace_editor", { command: "view", path: "c.md" }))).toBeUndefined();
    expect(writeTargetOf(execution("pwd", {}))).toBeUndefined();
    expect(writeTargetOf(execution("write", { file_path: "  " }))).toBeUndefined();
  });
});

describe("readOnlyRootOf", () => {
  let root = "";
  let readOnly = "";
  let writable = "";

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-readonly-")));
    readOnly = join(root, "pinned");
    writable = join(root, "pinned-extra");
    await mkdir(join(readOnly, "book"), { recursive: true });
    await mkdir(join(writable, "book"), { recursive: true });
    await writeFile(join(readOnly, "book", "a.md"), "a", "utf8");
    setAppliedWorkspaceBinding(bindingOf([
      mountOf("mount:pinned", readOnly, true),
      mountOf("mount:work", writable, false)
    ]));
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  it("matches a read-only root and its descendants, not a shared name prefix", async () => {
    expect(await readOnlyRootOf(join(readOnly, "book", "a.md"), undefined)).toBe(readOnly);
    expect(await readOnlyRootOf(readOnly, undefined)).toBe(readOnly);
    expect(await readOnlyRootOf(join(writable, "book", "a.md"), undefined)).toBeUndefined();
  });

  it("resolves a relative target against the session cwd", async () => {
    expect(await readOnlyRootOf(join("book", "a.md"), readOnly)).toBe(readOnly);
    expect(await readOnlyRootOf(join("book", "a.md"), writable)).toBeUndefined();
  });

  it("uses the filesystem containment API when it is composed", async () => {
    const contains = vi.fn((parent: unknown, child: unknown) =>
      String(child).startsWith(String(parent)));
    const fs: CanonicalFs = {
      resolve: async (path: string) => path,
      contains,
      processPath: (target: unknown) => String(target)
    };
    expect(await readOnlyRootOf(join(readOnly, "book", "a.md"), undefined, fs)).toBe(readOnly);
    expect(contains).toHaveBeenCalled();
  });
});

describe("applyReadOnlyRootsGuard", () => {
  let root = "";
  let readOnly = "";

  beforeEach(async () => {
    root = await realpath(await mkdtemp(join(tmpdir(), "muse-readonly-guard-")));
    readOnly = join(root, "pinned");
    await mkdir(join(readOnly, "book"), { recursive: true });
    await writeFile(join(readOnly, "book", "a.md"), "a", "utf8");
    setAppliedWorkspaceBinding(bindingOf([mountOf("mount:pinned", readOnly, true)]));
  });

  afterEach(() => {
    resetAppliedWorkspaceBinding();
  });

  it("denies a write inside a read-only Mount without advertising escalation", async () => {
    const decision = await harness().decide(
      execution("write", { file_path: join(readOnly, "book", "a.md") })
    );
    expect(decision.kind).toBe("deny");
    if (decision.kind !== "deny") throw new Error("expected a denial");
    expect(decision.reason).toContain("read-only");
    expect(decision.reason).toContain("mount:pinned");
    expect(decision.reason).not.toContain("[sandbox:");
    expect(decision.reason).not.toContain("sandbox_permissions");
  });

  it("leaves a writable target, a read-only tool command and an unknown tool alone", async () => {
    const { decide } = harness();
    expect(await decide(execution("write", { file_path: join(root, "book", "a.md") }))).toEqual({ kind: "allow" });
    expect(await decide(execution("str_replace_editor", { command: "view", path: join(readOnly, "book") })))
      .toEqual({ kind: "allow" });
    expect(await decide(execution("todo_write", {}))).toEqual({ kind: "allow" });
  });

  it("denies through the filesystem service when the service is composed", async () => {
    const fs = {
      resolve: async (path: string) => path,
      contains: (parent: unknown, child: unknown) => String(child).startsWith(String(parent)),
      processPath: (target: unknown) => String(target)
    };
    const decision = await harness({ fs }).decide(execution("edit", { file_path: join(readOnly, "book", "a.md") }));
    expect(decision.kind).toBe("deny");
  });
});
