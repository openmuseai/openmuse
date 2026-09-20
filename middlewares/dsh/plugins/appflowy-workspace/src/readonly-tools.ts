/**
 * Per-path write protection for read-only Mounts. The session-pinning guard in
 * `./readonly` protects a whole session created inside a read-only Mount, but a
 * read-only Mount nested inside a writable session root is admitted by the
 * `workspace-write` containment check — DSH has no per-path write deny-list, so
 * the decision is taken on the tool pipeline, which is where DSH's own
 * `docs/cookbook/adding-a-tool.md` places extensible allow/deny policy.
 *
 * This guard denies the fs-mutating tools (`write`, `edit`,
 * `str_replace_editor`) when the canonical target lies inside a read-only Mount.
 * Containment goes through `ctx.fs.resolve` + `ctx.fs.contains`, so symlinks,
 * Windows casing, 8.3 aliases and UNC spellings collapse to the backend's own
 * identity; when the filesystem service is absent the guard falls back to a
 * lexical `realpath` containment test.
 *
 * Limits, stated rather than implied: shell writes (`bash`/`pwsh`) do not touch
 * `ctx.fs`, and DSH has no path-aware shell policy, so a confined shell can
 * still write inside its own root — the session-pinning guard in `./readonly`
 * is the mode that also covers shell. `danger-full-access` disables the file
 * sandbox deployment-wide, and the denial text deliberately avoids DSH's
 * `[sandbox: …]` marker because that marker advertises an escalation to
 * `danger-full-access`.
 */
import { realpath } from "node:fs/promises";
import { isAbsolute, resolve as resolvePath } from "node:path";
import type { Context } from "@deepseek-ai/cordis";
import type { PreToolDecision, ToolExecution } from "@deepseek-ai/dsh-tools";
import { getAppliedWorkspaceBinding } from "./identity.js";
import { isInsideDirectory, readOnlyMountPaths } from "./readonly.js";

/** The path-bearing argument of each fs-mutating tool; `view` mutates nothing. */
const WRITE_PATH_OF: Record<string, (args: Record<string, unknown>) => string | undefined> = {
  write: args => (typeof args.file_path === "string" ? args.file_path : undefined),
  edit: args => (typeof args.file_path === "string" ? args.file_path : undefined),
  "str_replace_editor": args => (args.command === "view"
    ? undefined
    : typeof args.path === "string" ? args.path : undefined)
};

/** Structural read of the filesystem service's opaque-safe containment API. */
export interface CanonicalFs {
  resolve(path: string, opts?: { cwd?: string; signal?: AbortSignal }): Promise<unknown>;
  contains(parent: unknown, child: unknown): boolean;
  processPath(target: unknown): string;
}

/** Session identity carried by a tool execution. */
interface SessionCarrier {
  agent?: { session?: { header?: { cwd?: string } } };
}

const cwdOf = (exec: ToolExecution): string | undefined =>
  (exec as SessionCarrier).agent?.session?.header?.cwd;

/**
 * Absolute write target of one tool execution, or `undefined` for a call that
 * mutates no path.
 * @param exec - pending tool execution.
 */
export const writeTargetOf = (exec: ToolExecution): string | undefined => {
  const pick = WRITE_PATH_OF[exec.name];
  const args = exec.arguments;
  if (pick === undefined || args === null || typeof args !== "object") return undefined;
  const path = pick(args as Record<string, unknown>);
  return path === undefined || path.trim().length === 0 ? undefined : path;
};

/**
 * Whether `target` is a read-only Mount root or lies inside one.
 * @param target - absolute or session-relative write target.
 * @param cwd - session working directory for a relative target.
 * @param fs - filesystem service, when composed.
 * @returns the read-only Mount root that contains the target.
 */
export const readOnlyRootOf = async (
  target: string,
  cwd: string | undefined,
  fs?: CanonicalFs
): Promise<string | undefined> => {
  const roots = readOnlyMountPaths();
  if (roots.length === 0) return undefined;
  if (fs !== undefined) {
    const options = cwd === undefined ? {} : { cwd };
    const child = await fs.resolve(target, options).catch(() => undefined);
    if (child === undefined) return undefined;
    for (const root of roots) {
      const parent = await fs.resolve(root, {}).catch(() => undefined);
      if (parent !== undefined && fs.contains(parent, child)) return root;
    }
    return undefined;
  }
  let candidate = target;
  if (!isAbsolute(candidate) && cwd !== undefined) candidate = resolvePath(cwd, candidate);
  let canonical = candidate;
  try {
    canonical = await realpath(candidate);
  } catch {
    /* a target that does not exist yet keeps its lexical form */
  }
  return roots.find(root => isInsideDirectory(canonical, root));
};

/**
 * Deny a read-only Mount write at the tool pipeline, before the tool body runs.
 * @param ctx - plugin context; the filesystem service is read optionally.
 * @returns a disposer removing the listener.
 */
export const applyReadOnlyRootsGuard = (ctx: Context): (() => void) =>
  ctx.on(
    "tools/pre-execute",
    async (exec: ToolExecution, next: () => Promise<PreToolDecision>): Promise<PreToolDecision> => {
      const target = writeTargetOf(exec);
      if (target === undefined) return next();
      const fs = (ctx as { get?: (name: string) => unknown }).get?.("fs") as CanonicalFs | undefined;
      const root = await readOnlyRootOf(target, cwdOf(exec), fs);
      if (root === undefined) return next();
      const name = (getAppliedWorkspaceBinding()?.mounts ?? [])
        .find(mount => mount.dshWorkspacePath === root)?.displayName ?? root;
      return {
        kind: "deny",
        reason: `cannot write "${target}": Mount "${name}" is read-only in the Project Workspace binding`
      };
    },
    { global: true }
  );
