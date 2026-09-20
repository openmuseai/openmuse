/**
 * Panel surface for the Host Project Workspace binding: the read-only snapshot
 * the workspace chip renders, the SSE stream it follows, and the active-Mount
 * switch it posts back. The HTTP routes are registered by the panel ingress
 * (`@muse/dsh-appflowy/parent-bridge`); this module owns the payloads so the
 * document, the receipt and the panel can never disagree about the shape.
 *
 * The snapshot deliberately carries no device path: the panel is a browser
 * surface and paths stay behind `bindings/materialized/<mountRef>.path`.
 */
import { mkdir, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { JsonValue } from "@muse/host-bridge";
import { publishWorkspaceBindingEvent } from "./events.js";
import { bindingsDir } from "./home.js";
import {
  getAppliedWorkspaceBinding,
  orderMountWorkspaces,
  setAppliedWorkspaceBinding,
  type AppliedWorkspaceBinding,
  type DshWorkspaceRegistry
} from "./identity.js";

/** Panel path returning the applied binding snapshot. */
export const WORKSPACE_BINDING_PATH = "/muse/v1/workspace/binding";

/** Panel path streaming binding events as server-sent events. */
export const WORKSPACE_BINDING_EVENTS_PATH = "/muse/v1/workspace/binding/events";

/** Panel path switching the active Mount. */
export const WORKSPACE_ACTIVE_PATH = "/muse/v1/workspace/active";

/** Panel path resolving and dispatching one DSH resource-open intent. */
export const WORKSPACE_TARGET_OPEN_PATH = "/muse/v1/target.open";

/** Protocol tag of the panel binding snapshot. */
export const PANEL_BINDING_PROTOCOL = "muse.dsh/workspace-binding-panel/v1";

/** Protocol tag of the DSH -> Host active-Mount intent. */
export const ACTIVE_INTENT_PROTOCOL = "muse.workspace/active-intent/v1";

/** Intent file name inside the bindings directory. */
export const ACTIVE_INTENT_FILE_NAME = "workspace-active-intent.json";

/** Heartbeat interval of the SSE stream, in milliseconds. */
export const SSE_HEARTBEAT_MS = 15_000;

/**
 * Panel binding paths in one place, so an ingress registers the whole surface
 * without restating (or mistyping) a path.
 */
export const WORKSPACE_PANEL_PATHS = {
  binding: WORKSPACE_BINDING_PATH,
  events: WORKSPACE_BINDING_EVENTS_PATH,
  active: WORKSPACE_ACTIVE_PATH,
  targetOpen: WORKSPACE_TARGET_OPEN_PATH
} as const;

/** Absolute path of the active-Mount intent file. */
export const activeMountIntentFilePath = (): string => join(bindingsDir(), ACTIVE_INTENT_FILE_NAME);

/** One Mount as the panel sees it: identity, state and capability, never a path. */
export interface PanelBindingMount {
  readonly mountRef: string;
  readonly displayName: string;
  readonly dshWorkspaceId?: string;
  readonly state: "bound" | "failed";
  readonly readOnly: boolean;
  readonly mode: string;
  readonly code?: string;
  readonly message?: string;
}

/** Result of reading the applied binding for the panel. */
export type WorkspaceBindingSnapshotResult =
  | { readonly ok: true; readonly status: 200; readonly body: JsonValue }
  | { readonly ok: false; readonly status: 409; readonly error: "NO_BINDING" };

const panelMountsFor = (applied: AppliedWorkspaceBinding): PanelBindingMount[] => [
  ...applied.mounts.map(mount => ({
    mountRef: mount.mountRef,
    displayName: mount.displayName,
    dshWorkspaceId: mount.dshWorkspaceId,
    state: "bound" as const,
    readOnly: mount.readOnly,
    mode: mount.mode
  })),
  ...applied.failures.map(failure => ({
    mountRef: failure.mountRef,
    displayName: failure.displayName,
    state: "failed" as const,
    readOnly: true,
    mode: "unavailable",
    code: failure.code,
    message: failure.message
  }))
];

/**
 * Compose the panel snapshot of the applied binding.
 * @returns the snapshot, or `409 NO_BINDING` when no binding was applied yet.
 */
export const workspaceBindingSnapshot = (): WorkspaceBindingSnapshotResult => {
  const applied = getAppliedWorkspaceBinding();
  if (applied === undefined) {
    return { ok: false, status: 409, error: "NO_BINDING" };
  }
  return {
    ok: true,
    status: 200,
    body: {
      ok: true,
      protocol: PANEL_BINDING_PROTOCOL,
      bindingRevision: applied.bindingRevision,
      workspaceRef: applied.workspaceRef,
      title: applied.title,
      ...(applied.activeMountRef === undefined ? {} : { activeMountRef: applied.activeMountRef }),
      appliedAt: applied.appliedAt,
      mounts: panelMountsFor(applied) as unknown as JsonValue,
      prunedWorkspaceIds: [...applied.prunedWorkspaceIds]
    }
  };
};

/** Active-Mount intent the Host honours on its next publish. */
export interface ActiveMountIntentV1 {
  readonly protocol: typeof ACTIVE_INTENT_PROTOCOL;
  readonly workspaceRef: string;
  readonly mountRef: string;
  readonly requestedAt: number;
}

const writeActiveMountIntent = async (intent: ActiveMountIntentV1): Promise<void> => {
  await mkdir(bindingsDir(), { recursive: true });
  const target = activeMountIntentFilePath();
  const temporary = `${target}.${process.pid}.${Date.now()}.tmp`;
  await writeFile(temporary, `${JSON.stringify(intent, null, 2)}\n`, "utf8");
  await rename(temporary, target);
};

/** Result of a panel active-Mount switch. */
export type ActivateWorkspaceMountResult =
  | { readonly ok: true; readonly status: 200; readonly body: JsonValue }
  | { readonly ok: false; readonly status: 400 | 404 | 409; readonly error: string };

/**
 * Switch the active Mount from the panel: reorder the bound DSH workspaces so
 * the chosen Mount leads, remember it in memory and leave an intent the Host
 * adopts as the source of truth on its next publish.
 * @param registry - live workspace registry.
 * @param rawMountRef - `mountRef` posted by the panel.
 */
export const activateWorkspaceMount = async (
  registry: DshWorkspaceRegistry,
  rawMountRef: unknown
): Promise<ActivateWorkspaceMountResult> => {
  const mountRef = typeof rawMountRef === "string" ? rawMountRef.trim() : "";
  if (mountRef.length === 0 || mountRef.length > 256) {
    return { ok: false, status: 400, error: "MOUNT_REF_REQUIRED" };
  }
  const applied = getAppliedWorkspaceBinding();
  if (applied === undefined) {
    return { ok: false, status: 409, error: "NO_BINDING" };
  }
  if (applied.failures.some(failure => failure.mountRef === mountRef)) {
    return { ok: false, status: 409, error: "MOUNT_UNAVAILABLE" };
  }
  const target = applied.mounts.find(mount => mount.mountRef === mountRef);
  if (target === undefined) {
    return { ok: false, status: 404, error: "MOUNT_NOT_IN_BINDING" };
  }
  if (applied.activeMountRef === mountRef && applied.mounts[0]?.mountRef === mountRef) {
    return { ok: true, status: 200, body: { ok: true, activeMountRef: mountRef, idempotent: true } };
  }
  const ordered = [target, ...applied.mounts.filter(mount => mount.mountRef !== mountRef)];
  await orderMountWorkspaces(registry, ordered.map(mount => mount.dshWorkspaceId));
  setAppliedWorkspaceBinding({ ...applied, activeMountRef: mountRef, mounts: ordered });
  try {
    await writeActiveMountIntent({
      protocol: ACTIVE_INTENT_PROTOCOL,
      workspaceRef: applied.workspaceRef,
      mountRef,
      requestedAt: Date.now()
    });
  } catch {
    // The switch already took effect in DSH; the Host keeps the previous
    // active Mount until it publishes again.
  }
  publishWorkspaceBindingEvent("mount.activated", {
    workspaceRef: applied.workspaceRef,
    mountRef,
    dshWorkspaceId: target.dshWorkspaceId
  });
  return {
    ok: true,
    status: 200,
    body: { ok: true, activeMountRef: mountRef, idempotent: false }
  };
};
