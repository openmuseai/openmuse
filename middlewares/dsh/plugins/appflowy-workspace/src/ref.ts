/**
 * Resource-reference vocabulary shared by the DSH resolver, the panel ingress
 * and the Muse host opener.
 *
 * A `resourceRef` is Host-owned and opaque, and DSH never mints one from a
 * device path. What DSH can produce from a resolved legacy path is a locator in
 * the Host's own coordinate system — the Mount scope plus a mount-relative
 * POSIX path — and the Host turns that locator into an opaque ref
 * (`muse.resource-locator@1`, see `@muse/dsh-appflowy/open-intent`). This
 * module owns that intermediate vocabulary so every caller spells it the same
 * way, and owns the opaque grammar so a path-shaped value is refused before it
 * can reach a presentation request.
 */
import { relative } from "node:path";
import type { JsonValue } from "@muse/host-bridge";
import { isInsideDirectory } from "./readonly.js";

/**
 * Anchor-hint provider naming a mount-relative locator. The Host may resolve
 * the presented resource from the hint alone; the value never carries a device
 * path, only the Mount-relative POSIX path inside the Mount scope the request
 * already names.
 */
export const MOUNT_RELATIVE_ANCHOR_PROVIDER = "muse.mount-relative-path/v1";

/** Longest accepted opaque reference, matching the v2 presentation contract. */
export const MAX_OPAQUE_REF_LENGTH = 128;

/** Opaque reference grammar shared with the Host presentation contracts. */
const OPAQUE_REF = /^[A-Za-z0-9._~-]{1,128}$/;

/**
 * Whether a value is an opaque reference this system will carry.
 * @param value - candidate reference, typically from a request or a receipt.
 * @returns true when the value satisfies the opaque grammar.
 */
export const isOpaqueResourceRef = (value: unknown): value is string =>
  typeof value === "string" && OPAQUE_REF.test(value);

/**
 * Express one resolved entry in the Mount's own coordinates: a POSIX path
 * relative to the Mount root, empty for the root itself.
 * @param mountRoot - canonical device path of the granting Mount.
 * @param entryPath - canonical device path the resolver granted.
 * @returns the mount-relative POSIX path, or undefined when the entry is not
 * inside the Mount (defence in depth: the resolver already contained it).
 */
export const mountRelativePath = (mountRoot: string, entryPath: string): string | undefined => {
  if (entryPath !== mountRoot && !isInsideDirectory(entryPath, mountRoot)) return undefined;
  const value = relative(mountRoot, entryPath);
  return value === "" ? "" : value.split("\\").join("/");
};

/** One mount-relative locator, the form the Host resolves into an opaque ref. */
export interface MountRelativeLocator {
  readonly mountRef: string;
  readonly path: string;
}

/**
 * Build the anchor hint that carries a mount-relative locator.
 * @param locator - Mount scope and Mount-relative POSIX path of the target.
 * @returns the v2 anchor hint, with no device path in its value.
 */
export const mountRelativeAnchor = (locator: MountRelativeLocator): {
  readonly provider: string;
  readonly value: JsonValue;
} => ({
  provider: MOUNT_RELATIVE_ANCHOR_PROVIDER,
  value: { mountRef: locator.mountRef, path: locator.path }
});
