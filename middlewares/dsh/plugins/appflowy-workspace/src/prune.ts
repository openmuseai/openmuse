/**
 * Legacy workspace cleanup.
 *
 * Only records this plugin can prove it created are candidates: their path sits
 * under an `appflowy-workspaces` managed root that is NOT the current one (a
 * previous DSH home, e.g. after the product was renamed) and they are not a
 * currently bound Mount. Records that carry sessions are reported but kept
 * unless the caller forces removal, because deleting a registration ungroups
 * its sessions even though their logs survive.
 */
import type { DshWorkspace, DshWorkspaceRegistry } from "./identity.js";

/** Managed directory segment owned by this plugin inside a DSH home. */
const MANAGED_SEGMENT = "appflowy-workspaces";

export interface PruneOptions {
  readonly keepPaths: ReadonlySet<string>;
  /** Current managed root; records inside it are never candidates. */
  readonly currentManagedRoot: string;
  /** Remove records that still account sessions. Defaults to false. */
  readonly force?: boolean;
  readonly log?: (message: string, detail: Record<string, unknown>) => void;
}

export interface PrunedWorkspace {
  readonly id: string;
  readonly path: string;
  readonly reason: "legacy-managed-root" | "legacy-managed-root-with-sessions";
  readonly removed: boolean;
}

export interface PruneResult {
  readonly candidates: readonly PrunedWorkspace[];
  readonly removedIds: readonly string[];
}

const normalized = (path: string): string => path.replace(/\\/g, "/").replace(/\/+$/g, "");

const sessionCountOf = (workspace: DshWorkspace): number =>
  Array.isArray(workspace.sessionIds) ? workspace.sessionIds.length : 0;

/**
 * Remove DSH workspace registrations left behind by a previous DSH home.
 * @param registry - live workspace registry.
 * @param options - keep set, current managed root, and force flag.
 * @returns candidates examined and the ids actually removed.
 */
export const pruneLegacyWorkspaces = async (
  registry: DshWorkspaceRegistry,
  options: PruneOptions
): Promise<PruneResult> => {
  const keep = new Set([...options.keepPaths].map(normalized));
  const currentRoot = normalized(options.currentManagedRoot);
  const candidates: PrunedWorkspace[] = [];
  const removedIds: string[] = [];
  for (const workspace of registry.list()) {
    const path = normalized(workspace.path);
    if (keep.has(path)) continue;
    if (!path.includes(`/${MANAGED_SEGMENT}/`)) continue;
    if (path.startsWith(`${currentRoot}/`)) continue;
    const sessions = sessionCountOf(workspace);
    const reason = sessions > 0 ? "legacy-managed-root-with-sessions" : "legacy-managed-root";
    const removable = sessions === 0 || options.force === true;
    let removed = false;
    if (removable) {
      try {
        removed = await registry.delete(workspace.id);
      } catch (error) {
        options.log?.("legacy workspace removal was refused", {
          id: workspace.id,
          path: workspace.path,
          error: error instanceof Error ? error.message : String(error)
        });
        removed = false;
      }
    }
    if (removed) removedIds.push(workspace.id);
    candidates.push({ id: workspace.id, path: workspace.path, reason, removed });
    options.log?.("legacy workspace candidate", {
      id: workspace.id,
      path: workspace.path,
      reason,
      sessions,
      removed
    });
  }
  return { candidates, removedIds };
};
