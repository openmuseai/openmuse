/**
 * Host-published Project Workspace ↔ DSH Workspace binding document
 * (`muse.workspace/binding/v1`).
 *
 * One document describes one Host Project Workspace: its Mounts, their order,
 * the active Mount, and the materialization mode the DSH side must use. Device
 * absolute paths are never part of the document: a `host-path` Mount reads its
 * directory from `bindings/materialized/<mountRef>.path`, a file the Host owns
 * and writes with owner-only permissions inside DSH_HOME.
 */
import { isAbsolute, join } from "node:path";
import { bindingsDir, dshHomeDir } from "./home.js";

/** Protocol tag carried by a v1 binding document. */
export const BINDING_PROTOCOL = "muse.workspace/binding/v1";

/** Protocol tag recorded when a binding came from the legacy v0.5 hint. */
export const HINT_PROTOCOL = "muse.workspace/hint/v0.5";

/** File name of the binding document inside the bindings directory. */
export const BINDING_FILE_NAME = "workspace-binding.json";

/** Subdirectory holding one locator file per materialized Mount. */
export const MATERIALIZED_DIR_NAME = "materialized";

/** Subdirectory holding generated read-only projections. */
export const PROJECTIONS_DIR_NAME = "workspace-projections";

/** Provider family of a Mount, as declared by the Host. */
export type MountProviderKind =
  | "local"
  | "ssh-agent"
  | "sftp"
  | "cloud"
  | "muse-collab"
  | "unknown";

/** How the DSH side obtains a directory for a Mount. */
export type MountMaterializationMode = "host-path" | "read-only-projection";

/** Whether the Host grants writes on the Mount. */
export type MountRequestedMode = "read-write" | "read-only";

export interface BindingMountMaterializationV1 {
  readonly mode: MountMaterializationMode;
}

export interface BindingMountV1 {
  readonly mountRef: string;
  readonly displayName: string;
  readonly providerId: string;
  readonly providerKind: MountProviderKind;
  readonly order: number;
  readonly requestedMode: MountRequestedMode;
  /** Host device binding key; opaque to DSH. */
  readonly bindingKey?: string;
  /** DSH workspace id this Mount bound to before; a reuse hint, never authority. */
  readonly dshWorkspaceId?: string;
  readonly materialization: BindingMountMaterializationV1;
}

export interface WorkspaceBindingV1 {
  readonly protocol: typeof BINDING_PROTOCOL;
  readonly bindingRevision: number;
  /** Host Project Workspace identity (`UserWorkspacePB.workspaceId`). */
  readonly workspaceRef: string;
  readonly title: string;
  /** Mount the next DSH session should start in; absent means the lowest order. */
  readonly activeMountRef?: string;
  readonly issuedAt?: number;
  readonly mounts: readonly BindingMountV1[];
}

export type BindingParseResult =
  | { readonly ok: true; readonly binding: WorkspaceBindingV1 }
  | { readonly ok: false; readonly errors: readonly string[] };

const PROVIDER_KINDS: readonly MountProviderKind[] = [
  "local",
  "ssh-agent",
  "sftp",
  "cloud",
  "muse-collab",
  "unknown"
];

const MATERIALIZATION_MODES: readonly MountMaterializationMode[] = [
  "host-path",
  "read-only-projection"
];

const REQUESTED_MODES: readonly MountRequestedMode[] = ["read-write", "read-only"];

/**
 * Keys that would smuggle a device path into the document. Their presence is a
 * protocol violation, not an unknown-field warning.
 */
const FORBIDDEN_PATH_KEYS = new Set([
  "path",
  "root",
  "rootlocator",
  "locator",
  "absolutepath",
  "uri",
  "url"
]);

const TOP_LEVEL_KEYS = new Set([
  "protocol",
  "bindingRevision",
  "workspaceRef",
  "appflowyWorkspaceId",
  "title",
  "activeMountRef",
  "issuedAt",
  "mounts"
]);

const MOUNT_KEYS = new Set([
  "mountRef",
  "displayName",
  "providerId",
  "providerKind",
  "order",
  "requestedMode",
  "bindingKey",
  "dshWorkspaceId",
  "materialization"
]);

/** Absolute path of the binding document. */
export const bindingFilePath = (): string => join(bindingsDir(), BINDING_FILE_NAME);

/** Deterministic locator file the Host writes for a `host-path` Mount. */
export const materializedPathFile = (mountRef: string): string =>
  join(bindingsDir(), MATERIALIZED_DIR_NAME, `${sanitizeMountRef(mountRef)}.path`);

/** Deterministic generated directory used by a `read-only-projection` Mount. */
export const projectionDirFor = (mountRef: string): string =>
  join(dshHomeDir(), PROJECTIONS_DIR_NAME, sanitizeMountRef(mountRef));

/**
 * File-name safe form of an opaque Mount ref. The Host implements the same rule
 * so both sides derive one locator file name per Mount.
 * @param mountRef - opaque Mount identity from the binding document.
 * @returns a `[A-Za-z0-9._-]`-only name of at most 128 characters.
 */
export const sanitizeMountRef = (mountRef: string): string => {
  const cleaned = mountRef.replace(/[^A-Za-z0-9._-]+/g, "_").replace(/^_+|_+$/g, "");
  return cleaned.length > 0 ? cleaned.slice(0, 128) : "mount";
};

/**
 * Provider family for a Host provider id.
 * @param providerId - Host provider identity, e.g. `muse.workspace.local.v1`.
 * @returns the declared family, or `unknown` when the id is unrecognized.
 */
export const providerKindOf = (providerId: string): MountProviderKind => {
  const normalized = providerId.trim().toLowerCase();
  if (normalized.includes("local")) return "local";
  if (normalized.includes("ssh")) return "ssh-agent";
  if (normalized.includes("sftp")) return "sftp";
  if (normalized.includes("cloud")) return "cloud";
  if (normalized.includes("collab")) return "muse-collab";
  return "unknown";
};

const isRecord = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);

const nonEmptyString = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim().length > 0 ? value.trim() : undefined;

const rejectForbiddenKeys = (
  value: Record<string, unknown>,
  where: string,
  errors: string[]
): void => {
  for (const key of Object.keys(value)) {
    if (FORBIDDEN_PATH_KEYS.has(key.toLowerCase())) {
      errors.push(`${where}.${key}: device paths are not allowed in a binding document`);
    }
  }
};

const rejectUnknownKeys = (
  value: Record<string, unknown>,
  allowed: ReadonlySet<string>,
  where: string,
  errors: string[]
): void => {
  for (const key of Object.keys(value)) {
    if (!allowed.has(key)) errors.push(`${where}.${key}: unknown field`);
  }
};

const parseMount = (value: unknown, index: number, errors: string[]): BindingMountV1 | undefined => {
  const where = `mounts[${index}]`;
  if (!isRecord(value)) {
    errors.push(`${where}: expected an object`);
    return undefined;
  }
  rejectForbiddenKeys(value, where, errors);
  rejectUnknownKeys(value, MOUNT_KEYS, where, errors);
  const mountRef = nonEmptyString(value.mountRef);
  const displayName = nonEmptyString(value.displayName);
  const providerId = nonEmptyString(value.providerId);
  if (mountRef === undefined) errors.push(`${where}.mountRef: required non-empty string`);
  if (displayName === undefined) errors.push(`${where}.displayName: required non-empty string`);
  if (providerId === undefined) errors.push(`${where}.providerId: required non-empty string`);
  const order = value.order;
  if (order !== undefined && (!Number.isInteger(order) || (order as number) < 0)) {
    errors.push(`${where}.order: expected a non-negative integer`);
  }
  const requestedMode = value.requestedMode;
  if (requestedMode !== undefined && !REQUESTED_MODES.includes(requestedMode as MountRequestedMode)) {
    errors.push(`${where}.requestedMode: expected read-write or read-only`);
  }
  const providerKind = value.providerKind;
  if (providerKind !== undefined && !PROVIDER_KINDS.includes(providerKind as MountProviderKind)) {
    errors.push(`${where}.providerKind: unknown provider family`);
  }
  const materialization = value.materialization;
  let mode: MountMaterializationMode | undefined;
  if (materialization === undefined) {
    mode = providerId !== undefined && providerKindOf(providerId) === "local"
      ? "host-path"
      : "read-only-projection";
  } else if (!isRecord(materialization)) {
    errors.push(`${where}.materialization: expected an object`);
  } else {
    rejectForbiddenKeys(materialization, `${where}.materialization`, errors);
    rejectUnknownKeys(materialization, new Set(["mode"]), `${where}.materialization`, errors);
    const declared = materialization.mode;
    if (!MATERIALIZATION_MODES.includes(declared as MountMaterializationMode)) {
      errors.push(`${where}.materialization.mode: expected host-path or read-only-projection`);
    } else {
      mode = declared as MountMaterializationMode;
    }
  }
  if (
    mountRef === undefined
    || displayName === undefined
    || providerId === undefined
    || mode === undefined
  ) {
    return undefined;
  }
  return {
    mountRef,
    displayName,
    providerId,
    providerKind: (providerKind as MountProviderKind | undefined) ?? providerKindOf(providerId),
    order: typeof order === "number" ? order : index,
    requestedMode: (requestedMode as MountRequestedMode | undefined) ?? "read-write",
    ...(nonEmptyString(value.bindingKey) === undefined
      ? {}
      : { bindingKey: nonEmptyString(value.bindingKey)! }),
    ...(nonEmptyString(value.dshWorkspaceId) === undefined
      ? {}
      : { dshWorkspaceId: nonEmptyString(value.dshWorkspaceId)! }),
    materialization: { mode }
  };
};

/**
 * Validate one binding document. Every rejection is reported: an invalid
 * document is refused as a whole, never partially applied.
 * @param raw - binding document JSON text.
 * @returns the parsed binding, or the complete list of violations.
 */
export const parseBinding = (raw: string): BindingParseResult => {
  let data: unknown;
  try {
    data = JSON.parse(raw) as unknown;
  } catch (error) {
    return { ok: false, errors: [`invalid JSON: ${error instanceof Error ? error.message : String(error)}`] };
  }
  if (!isRecord(data)) return { ok: false, errors: ["document: expected an object"] };
  const errors: string[] = [];
  rejectForbiddenKeys(data, "document", errors);
  rejectUnknownKeys(data, TOP_LEVEL_KEYS, "document", errors);
  if (data.protocol !== BINDING_PROTOCOL) {
    errors.push(`document.protocol: expected ${BINDING_PROTOCOL}`);
  }
  const workspaceRef = nonEmptyString(data.workspaceRef) ?? nonEmptyString(data.appflowyWorkspaceId);
  if (workspaceRef === undefined) {
    errors.push("document.workspaceRef: required non-empty string");
  }
  const title = nonEmptyString(data.title) ?? workspaceRef ?? "Workspace";
  const revision = data.bindingRevision;
  if (revision !== undefined && (!Number.isInteger(revision) || (revision as number) < 0)) {
    errors.push("document.bindingRevision: expected a non-negative integer");
  }
  const rawMounts = data.mounts;
  if (rawMounts !== undefined && !Array.isArray(rawMounts)) {
    errors.push("document.mounts: expected an array");
  }
  const mounts: BindingMountV1[] = [];
  if (Array.isArray(rawMounts)) {
    rawMounts.forEach((entry, index) => {
      const mount = parseMount(entry, index, errors);
      if (mount !== undefined) mounts.push(mount);
    });
  }
  const seen = new Set<string>();
  for (const mount of mounts) {
    if (seen.has(mount.mountRef)) errors.push(`mounts: duplicate mountRef ${mount.mountRef}`);
    seen.add(mount.mountRef);
  }
  const activeMountRef = nonEmptyString(data.activeMountRef);
  if (activeMountRef !== undefined && !seen.has(activeMountRef)) {
    errors.push(`document.activeMountRef: ${activeMountRef} is not one of the declared mounts`);
  }
  if (errors.length > 0) return { ok: false, errors };
  const ordered = [...mounts].sort((left, right) => left.order - right.order);
  return {
    ok: true,
    binding: {
      protocol: BINDING_PROTOCOL,
      bindingRevision: typeof revision === "number" ? revision : 0,
      workspaceRef: workspaceRef!,
      title,
      ...(activeMountRef === undefined ? {} : { activeMountRef }),
      ...(typeof data.issuedAt === "number" ? { issuedAt: data.issuedAt } : {}),
      mounts: ordered
    }
  };
};

/**
 * Convert a legacy v0.5 hint (or a Web `workspace.bind`) into a single-Mount
 * binding so one applier handles both ingresses.
 * @param hint - legacy hint fields.
 * @returns an equivalent v1 binding document.
 */
export const bindingFromHint = (hint: {
  readonly appflowyWorkspaceId: string;
  readonly title: string;
  readonly projectRoot?: string;
}): WorkspaceBindingV1 => {
  const projectRoot = hint.projectRoot?.trim();
  const hasProject = projectRoot !== undefined && projectRoot.length > 0 && isAbsolute(projectRoot);
  return {
    protocol: BINDING_PROTOCOL,
    bindingRevision: 0,
    workspaceRef: hint.appflowyWorkspaceId,
    title: hint.title,
    mounts: hasProject
      ? [{
          mountRef: `hint:${hint.appflowyWorkspaceId}`,
          displayName: hint.title,
          providerId: "muse.workspace.local.v1",
          providerKind: "local",
          order: 0,
          requestedMode: "read-write",
          materialization: { mode: "host-path" }
        }]
      : [],
    ...(hasProject ? { activeMountRef: `hint:${hint.appflowyWorkspaceId}` } : {})
  };
};
