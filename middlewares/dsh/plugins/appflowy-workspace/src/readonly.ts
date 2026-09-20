/**
 * Read-only Mount write protection. DSH expresses file-effect policy as one
 * mode plus one workspace root, so a Mount the Host published as
 * `requestedMode: read-only` is protected by pinning each session created
 * inside it to `read-only`: the confined filesystem and shell backends both
 * resolve that mode through `ctx.sandboxPolicy`, so mutations are denied with
 * the standard `file access denied under read-only mode` marker.
 *
 * A session in a writable Mount is untouched. Under `workspace-write` a sibling
 * Mount outside the session root is already denied by containment, while
 * `danger-full-access` disables the file sandbox deployment-wide — the mode text
 * says so, and this guard does not claim otherwise.
 */
import { realpath } from "node:fs/promises";
import { isAbsolute, relative } from "node:path";
import type { Context } from "@deepseek-ai/cordis";
import { setSandboxMode } from "@deepseek-ai/dsh-sandbox-policy";
import type { Session } from "@deepseek-ai/dsh-session";
import { getAppliedWorkspaceBinding } from "./identity.js";

/** Structural read of the sandbox policy service; the mode is all this needs. */
interface SandboxModeReader {
  sandboxPolicy?: { resolve(request: { session: Session }): { mode: string } };
}

/** Canonical directories of the Mounts the applied binding marked read-only. */
export const readOnlyMountPaths = (): string[] =>
  (getAppliedWorkspaceBinding()?.mounts ?? [])
    .filter(mount => mount.readOnly)
    .map(mount => mount.dshWorkspacePath);

/**
 * Whether `cwd` is `root` itself or lies beneath it. `frontend-extra` is not
 * inside `frontend`, so a shared name prefix is not containment.
 * @param cwd - session working directory.
 * @param root - read-only Mount directory.
 */
export const isInsideDirectory = (cwd: string, root: string): boolean => {
  const child = relative(root, cwd);
  return child === "" || (!child.startsWith("..") && !isAbsolute(child));
};

/**
 * Pin one session to `read-only` when it was created inside a read-only Mount.
 * @param session - freshly created session.
 * @param host - context carrying the sandbox policy, when composed.
 * @returns whether a mode event was appended.
 */
export const enforceReadOnlyMountSession = async (
  session: Session,
  host: SandboxModeReader = {}
): Promise<boolean> => {
  const cwd = session.header.cwd;
  if (cwd === undefined) return false;
  const roots = readOnlyMountPaths();
  if (roots.length === 0) return false;
  let canonical = cwd;
  try {
    canonical = await realpath(cwd);
  } catch {
    /* an unresolvable cwd cannot be proven inside a read-only Mount */
  }
  if (!roots.some(root => isInsideDirectory(canonical, root))) return false;
  if (host.sandboxPolicy?.resolve({ session }).mode === "read-only") return false;
  setSandboxMode(session, "read-only");
  return true;
};

/**
 * Register the read-only Mount guard for sessions created after the log opens.
 * Sessions that already existed when this plugin loaded keep their mode.
 * @param ctx - plugin context.
 * @returns a disposer removing the listener.
 */
export const applyReadOnlyMountGuard = (ctx: Context): (() => void) =>
  ctx.on(
    "session/created",
    (session: Session) => {
      void enforceReadOnlyMountSession(session, ctx as SandboxModeReader).catch(error => {
        console.error("[muse-appflowy-workspace] read-only mount guard failed", error);
      });
    },
    { global: true }
  );
