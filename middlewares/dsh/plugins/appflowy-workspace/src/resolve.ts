/**
 * `resolveWithinBinding`: the DSH half of the resource-open routing chain
 * (RLO-02/RLO-03). A request may name an opaque `resourceRef`, a `mountRef`, or
 * the legacy `{ path, cwd }` pair; every form is resolved to exactly one Mount
 * of the applied binding before any surface is opened.
 *
 * A `resourceRef` is opaque and its interpretation belongs to the Host, so DSH
 * only maps the refs it can: a ref that names a Mount scope selects that Mount,
 * anything else is dispatched under the active Mount's authorization. A ref that
 * is path-shaped is rejected instead of being treated as an identity — the
 * reference protocol carries no device path.
 *
 * A legacy `{ path, cwd }` pair is a compatibility adapter: it is contained
 * against every Mount root (longest root wins, so a file in a second Mount is
 * still reachable) and a miss is `OPEN_DENIED(MOUNT_NOT_IN_BINDING)`. It never
 * falls back to "any absolute path", so a forged or out-of-binding path is
 * rejected rather than opened. The resolved device path stays inside DSH and is
 * never part of the returned panel payload.
 */
import { isAbsolute, resolve as resolvePath } from "node:path";
import { realpath } from "node:fs/promises";
import { getAppliedWorkspaceBinding, type AppliedMount } from "./identity.js";
import { isInsideDirectory } from "./readonly.js";
import { isOpaqueResourceRef } from "./ref.js";

/** Longest accepted legacy path, matching the panel channel's message bound. */
const MAX_LEGACY_PATH = 4096;

/** How a request was authorized against the binding. */
export type BindingAccessVia = "resource-ref" | "mount-ref" | "legacy-path";

/** Resolution failure with the panel status that carries it. */
export interface BindingAccessDenied {
  readonly ok: false;
  readonly status: 400 | 403 | 404 | 409;
  readonly code:
    | "NO_BINDING"
    | "RESOURCE_REF_INVALID"
    | "MOUNT_NOT_IN_BINDING"
    | "MOUNT_UNAVAILABLE"
    | "OPEN_DENIED"
    | "MOUNT_READ_ONLY"
    | "PATH_REQUIRED";
  readonly message: string;
}

/** Resolution success: exactly one Mount may open the target. */
export interface BindingAccessGranted {
  readonly ok: true;
  readonly mount: AppliedMount;
  readonly via: BindingAccessVia;
  readonly disposition: "view" | "edit";
  /** Canonical device path of the entry, kept inside DSH. */
  readonly entryPath: string;
  /** Set when the resolution came from the legacy path adapter. */
  readonly audit?: "resolve.legacy";
}

/** One resolved open target. */
export type BindingAccess = BindingAccessGranted | BindingAccessDenied;

const denied = (
  status: BindingAccessDenied["status"],
  code: BindingAccessDenied["code"],
  message: string
): BindingAccessDenied => ({ ok: false, status, code, message });

const nonEmpty = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim().length > 0 ? value : undefined;

/**
 * Canonical form of a legacy target: realpath when it exists, lexical absolute
 * form otherwise, so a not-yet-created entry still resolves inside its Mount.
 * @param path - legacy path from the request.
 * @param cwd - session working directory, when the request supplies one.
 */
export const canonicalLegacyPath = async (
  path: string,
  cwd: string | undefined
): Promise<string | undefined> => {
  const absolute = isAbsolute(path)
    ? path
    : cwd === undefined ? undefined : resolvePath(cwd, path);
  if (absolute === undefined) return undefined;
  try {
    return await realpath(absolute);
  } catch {
    return absolute;
  }
};

/**
 * Resolve one open target against the applied binding.
 * @param request - panel request fields; unknown members are ignored.
 * @returns the granting Mount, or the denial that must surface to the caller.
 */
export const resolveWithinBinding = async (
  request: Record<string, unknown>
): Promise<BindingAccess> => {
  const binding = getAppliedWorkspaceBinding();
  const firstMount = binding?.mounts[0];
  if (binding === undefined || firstMount === undefined) {
    return denied(409, "NO_BINDING", "no Project Workspace binding is applied");
  }
  const requestedDisposition = request.disposition === "edit" ? "edit" : "view";
  const ref = nonEmpty(request.resourceRef);
  const mountRef = nonEmpty(request.mountRef);
  const path = nonEmpty(request.path);
  const cwd = nonEmpty(request.cwd);

  const grant = (mount: AppliedMount, via: BindingAccessVia, entryPath: string): BindingAccess => {
    if (mount.readOnly && requestedDisposition === "edit") {
      return denied(
        403,
        "MOUNT_READ_ONLY",
        `Mount "${mount.displayName}" is read-only in the Project Workspace binding`
      );
    }
    return { ok: true, mount, via, disposition: requestedDisposition, entryPath };
  };
  const byMountRef = (value: string): BindingAccessDenied | AppliedMount => {
    const found = binding.mounts.find(mount => mount.mountRef === value);
    return found ?? denied(404, "MOUNT_NOT_IN_BINDING", `${value} is not a Mount of this binding`);
  };
  const activeMount = binding.activeMountRef === undefined
    ? firstMount
    : binding.mounts.find(mount => mount.mountRef === binding.activeMountRef) ?? firstMount;

  if (ref !== undefined) {
    if (!isOpaqueResourceRef(ref)) {
      return denied(
        400,
        "RESOURCE_REF_INVALID",
        "resourceRef must be an opaque reference, not a device path"
      );
    }
    const scoped = binding.mounts.find(mount => mount.mountRef === ref);
    if (scoped !== undefined) return grant(scoped, "resource-ref", scoped.dshWorkspacePath);
    return grant(activeMount, "resource-ref", activeMount.dshWorkspacePath);
  }

  if (mountRef !== undefined) {
    const found = byMountRef(mountRef);
    if ("ok" in found) return found;
    return grant(found, "mount-ref", found.dshWorkspacePath);
  }

  if (path === undefined) {
    return denied(400, "PATH_REQUIRED", "one of resourceRef, mountRef or path is required");
  }
  if (path.length > MAX_LEGACY_PATH || path.includes("\u0000")) {
    return denied(400, "RESOURCE_REF_INVALID", "path exceeds the accepted legacy form");
  }
  const canonical = await canonicalLegacyPath(path, cwd ?? activeMount.dshWorkspacePath);
  if (canonical === undefined) {
    return denied(400, "RESOURCE_REF_INVALID", "a relative path needs a cwd or an active Mount");
  }
  const roots = [...binding.mounts].sort(
    (left, right) => right.dshWorkspacePath.length - left.dshWorkspacePath.length
  );
  const mount = roots.find(candidate => isInsideDirectory(canonical, candidate.dshWorkspacePath));
  if (mount === undefined) {
    console.warn("[muse-appflowy-workspace] resolve.legacy denied", {
      rule: "MOUNT_NOT_IN_BINDING",
      target: canonical,
      bindingRevision: binding.bindingRevision
    });
    return denied(
      403,
      "OPEN_DENIED",
      "the target is not inside any Mount of this Project Workspace binding"
    );
  }
  console.info("[muse-appflowy-workspace] resolve.legacy", {
    mountRef: mount.mountRef,
    displayName: mount.displayName,
    target: canonical,
    bindingRevision: binding.bindingRevision
  });
  const granted = grant(mount, "legacy-path", canonical);
  return "ok" in granted && granted.ok ? { ...granted, audit: "resolve.legacy" } : granted;
};
