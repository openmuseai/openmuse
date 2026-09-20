import { createHash } from "node:crypto";
import { mkdirSync, watch, type FSWatcher } from "node:fs";
import { mkdir, readFile, readdir, realpath, stat, writeFile } from "node:fs/promises";
import { dirname, basename, isAbsolute, join } from "node:path";
import type { Context } from "@deepseek-ai/cordis";
import {
  BINDING_FILE_NAME,
  BINDING_PROTOCOL,
  HINT_PROTOCOL,
  MATERIALIZED_DIR_NAME,
  bindingFilePath,
  parseBinding,
  type MountMaterializationMode,
  type WorkspaceBindingV1
} from "./binding.js";
import { resetLastWorkspaceCatalog } from "./catalog.js";
import { publishWorkspaceBindingEvent } from "./events.js";
import { bindingsDir, dshHomeDir } from "./home.js";
import { materializeMount } from "./materialize.js";
import { pruneLegacyWorkspaces } from "./prune.js";
import { applyReadOnlyMountGuard } from "./readonly.js";
import { applyReadOnlyRootsGuard } from "./readonly-tools.js";
import { RECEIPT_PROTOCOL, writeBindingReceipt, type BindingReceiptMount } from "./receipt.js";

/** Display title used when the AppFlowy hint omits a name. */
export const APPFLOWY_WORKSPACE_TITLE = "AppFlowy";

/** Thrown when a caller tries to unregister an AppFlowy-bound DSH workspace. */
export class AppFlowyWorkspacePinnedError extends Error {
  constructor(readonly workspaceId: string) {
    super("AppFlowy workspace cannot be deleted");
    this.name = "AppFlowyWorkspacePinnedError";
  }
}

/** Hint written by the Flutter shell when the current AppFlowy workspace changes. */
export interface AppFlowyWorkspaceHint {
  readonly appflowyWorkspaceId: string;
  readonly title: string;
  readonly updatedAt?: number;
  /** Host-selected local Project Workspace root. Never accepted if relative. */
  readonly projectRoot?: string;
}

/** Minimal DSH workspaceRegistry surface used by the AppFlowy binder. */
export interface DshWorkspace {
  readonly id: string;
  readonly path: string;
  readonly title: string;
  readonly sessionIds?: readonly string[];
  setTitle?(title: string): Promise<void>;
}

export interface DshWorkspaceRegistry {
  create(path: string, title?: string): Promise<DshWorkspace>;
  resolveByPath(path: string): Promise<DshWorkspace | undefined>;
  get(id: string): DshWorkspace | undefined;
  delete(id: string): Promise<boolean>;
  list(): DshWorkspace[];
  insertBefore?(id: string, beforeId?: string): Promise<readonly string[]>;
}

type HostContext = Context & { workspaceRegistry: DshWorkspaceRegistry };

const pinnedByRegistry = new WeakMap<DshWorkspaceRegistry, Set<string>>();

/** Root of per-AppFlowy-workspace DSH cwd directories. */
export const appFlowyWorkspacesRoot = (): string => {
  const fromEnv = process.env.MUSE_APPFLOWY_DSH_WORKSPACE_ROOT?.trim();
  if (fromEnv && fromEnv.length > 0) return fromEnv;
  return join(dshHomeDir(), "appflowy-workspaces");
};

/** Legacy v0.5 hint file location (kept for Host versions that predate v1). */
export const hintFilePath = (): string => {
  const fromEnv = process.env.MUSE_APPFLOWY_WORKSPACE_HINT?.trim();
  if (fromEnv && fromEnv.length > 0) return fromEnv;
  return join(bindingsDir(), "current-appflowy-workspace.json");
};

/** Thrown when the published binding document violates the v1 contract. */
export class BindingDocumentError extends Error {
  constructor(readonly errors: readonly string[]) {
    super(`binding document rejected: ${errors.join("; ")}`);
    this.name = "BindingDocumentError";
  }
}

/** Directory used as the DSH cwd for a single-workspace override (tests / legacy). */
export const appFlowyWorkspaceDir = (): string =>
  process.env.MUSE_APPFLOWY_DSH_WORKSPACE
  ?? join(appFlowyWorkspacesRoot(), "default");

export const appFlowyWorkspaceTitle = (): string => {
  const fromEnv = process.env.MUSE_APPFLOWY_WORKSPACE_TITLE?.trim();
  return fromEnv && fromEnv.length > 0 ? fromEnv : APPFLOWY_WORKSPACE_TITLE;
};

export const sanitizeWorkspaceId = (id: string): string => {
  const cleaned = id.replace(/[^A-Za-z0-9._-]+/g, "_").replace(/^_+|_+$/g, "");
  return cleaned.length > 0 ? cleaned.slice(0, 128) : "workspace";
};

export const workspaceDirForId = (appflowyWorkspaceId: string): string =>
  join(appFlowyWorkspacesRoot(), sanitizeWorkspaceId(appflowyWorkspaceId));

export const parseHint = (raw: string): AppFlowyWorkspaceHint | undefined => {
  let data: unknown;
  try {
    data = JSON.parse(raw) as unknown;
  } catch {
    return undefined;
  }
  if (data === null || typeof data !== "object") return undefined;
  const record = data as Record<string, unknown>;
  const id = typeof record.appflowyWorkspaceId === "string"
    ? record.appflowyWorkspaceId.trim()
    : "";
  if (id.length === 0) return undefined;
  const title = typeof record.title === "string" && record.title.trim().length > 0
    ? record.title.trim()
    : APPFLOWY_WORKSPACE_TITLE;
  const projectRoot = typeof record.projectRoot === "string"
    && record.projectRoot.trim().length > 0
    && isAbsolute(record.projectRoot.trim())
    ? record.projectRoot.trim()
    : undefined;
  return {
    appflowyWorkspaceId: id,
    title,
    ...(typeof record.updatedAt === "number" ? { updatedAt: record.updatedAt } : {}),
    ...(projectRoot === undefined ? {} : { projectRoot })
  };
};

const pinPath = (registry: DshWorkspaceRegistry, canonical: string): void => {
  let pinned = pinnedByRegistry.get(registry);
  if (pinned === undefined) {
    pinned = new Set<string>();
    pinnedByRegistry.set(registry, pinned);
    const originalDelete = registry.delete.bind(registry);
    registry.delete = async (id: string): Promise<boolean> => {
      const workspace = registry.get(id);
      if (workspace !== undefined && pinned!.has(workspace.path)) {
        throw new AppFlowyWorkspacePinnedError(workspace.id);
      }
      return originalDelete(id);
    };
  }
  pinned.add(canonical);
};

const writeReadme = async (canonical: string, title: string, appflowyWorkspaceId?: string): Promise<void> => {
  await writeFile(
    join(canonical, "README.md"),
    [
      `# ${title}`,
      "",
      "This is the DSH working directory bound to an AppFlowy workspace.",
      ...(appflowyWorkspaceId === undefined ? [] : [`AppFlowy workspace id: ${appflowyWorkspaceId}`]),
      "AppFlowy pages are not files in this folder. glob/ls will only see README.md.",
      "List pages with muse_workspace_list_views (Host sidebar catalog, then Cloud folder collab).",
      "Newly created or imported pages appear on the next list call.",
      "Documents are read and written through Muse tools, not as files here.",
      ""
    ].join("\n")
  );
};

const prepend = async (registry: DshWorkspaceRegistry, workspace: DshWorkspace): Promise<void> => {
  const insertBefore = registry.insertBefore?.bind(registry);
  if (insertBefore === undefined) return;
  const first = registry.list()[0];
  if (first === undefined || first.id === workspace.id) return;
  await insertBefore(workspace.id, first.id);
};

/**
 * Ensure a DSH workspace exists at `directory`, pin it against delete, and
 * optionally rename / prepend it. AppFlowy documents stay on Muse tools.
 */
export const bindAppFlowyWorkspaceAt = async (
  registry: DshWorkspaceRegistry,
  input: {
    directory: string;
    title: string;
    appflowyWorkspaceId?: string;
    managedDirectory?: boolean;
  }
): Promise<DshWorkspace> => {
  if (input.managedDirectory !== false) {
    await mkdir(input.directory, { recursive: true });
  }
  const canonical = await realpath(input.directory);
  if (input.managedDirectory !== false) {
    await writeReadme(canonical, input.title, input.appflowyWorkspaceId);
  }
  pinPath(registry, canonical);

  const existing = await registry.resolveByPath(canonical);
  if (existing !== undefined) {
    if (existing.title !== input.title && existing.setTitle !== undefined) {
      await existing.setTitle(input.title);
    }
    await prepend(registry, existing);
    return existing;
  }
  const created = await registry.create(canonical, input.title);
  pinPath(registry, created.path);
  await prepend(registry, created);
  return created;
};

/**
 * Ensure the AppFlowy-bound DSH workspace exists and cannot be deleted.
 * Uses `MUSE_APPFLOWY_DSH_WORKSPACE` when set (tests); otherwise the default cwd.
 */
export const bindAppFlowyWorkspace = async (
  registry: DshWorkspaceRegistry
): Promise<DshWorkspace> =>
  bindAppFlowyWorkspaceAt(registry, {
    directory: appFlowyWorkspaceDir(),
    title: appFlowyWorkspaceTitle()
  });

/** One Mount that is bound in DSH. */
export interface AppliedMount {
  readonly mountRef: string;
  readonly displayName: string;
  readonly title: string;
  readonly dshWorkspaceId: string;
  readonly dshWorkspacePath: string;
  readonly mode: MountMaterializationMode | "managed-scratch";
  readonly readOnly: boolean;
  readonly managedDirectory: boolean;
}

/** Outcome of applying one binding revision. */
export interface AppliedWorkspaceBinding {
  readonly protocol: string;
  readonly bindingRevision: number;
  readonly workspaceRef: string;
  readonly title: string;
  readonly activeMountRef?: string;
  readonly mounts: readonly AppliedMount[];
  readonly failures: readonly {
    readonly mountRef: string;
    readonly displayName: string;
    readonly code: string;
    readonly message: string;
  }[];
  readonly prunedWorkspaceIds: readonly string[];
  /** Apply timestamp, used by the panel surface and the SSE stream. */
  readonly appliedAt: number;
}

let lastAppliedBinding: AppliedWorkspaceBinding | undefined;

/**
 * Digest of the binding inputs the last apply consumed: the document bytes plus
 * the stats of every locator file. The watcher fires more than once for one Host
 * publish, so identical inputs must not apply twice; a repaired locator changes
 * the signature and still retries a Mount that failed to materialize.
 */
let lastAppliedSource: string | undefined;

/** Last binding applied by this plugin (v1 document, legacy hint or Web bind). */
export const getAppliedWorkspaceBinding = (): AppliedWorkspaceBinding | undefined => lastAppliedBinding;

/** Test helper: forget the in-memory applied binding. */
export const resetAppliedWorkspaceBinding = (): void => {
  lastAppliedBinding = undefined;
  lastAppliedSource = undefined;
};

/**
 * Replace the in-memory applied binding. Owned by the binding modules: the
 * panel active-Mount switch rewrites the order without re-materializing.
 * @param applied - the binding to remember, or `undefined` to forget it.
 */
export const setAppliedWorkspaceBinding = (
  applied: AppliedWorkspaceBinding | undefined
): void => {
  lastAppliedBinding = applied;
};

const logBinding = (message: string, detail: Record<string, unknown>): void => {
  console.error("[muse-appflowy-workspace]", message, JSON.stringify(detail));
};

const uniqueTitle = (base: string, projectTitle: string, taken: Set<string>): string => {
  const trimmed = base.trim().length > 0 ? base.trim() : APPFLOWY_WORKSPACE_TITLE;
  if (!taken.has(trimmed)) return trimmed;
  const qualified = `${projectTitle.trim()} · ${trimmed}`;
  if (!taken.has(qualified)) return qualified;
  for (let index = 2; index < 1000; index += 1) {
    const candidate = `${qualified} (${index})`;
    if (!taken.has(candidate)) return candidate;
  }
  return `${qualified} (${taken.size + 1})`;
};

/**
 * Order mounted workspaces: active Mount first, then the declared Mount order.
 * Workspaces this plugin does not own keep their relative order.
 * @param registry - live workspace registry.
 * @param orderedIds - DSH workspace ids in the intended display order.
 */
export const orderMountWorkspaces = async (
  registry: DshWorkspaceRegistry,
  orderedIds: readonly string[]
): Promise<void> => {
  const insertBefore = registry.insertBefore?.bind(registry);
  if (insertBefore === undefined || orderedIds.length === 0) return;
  const primaryId = orderedIds[0]!;
  const head = registry.list()[0];
  if (head !== undefined && head.id !== primaryId) await insertBefore(primaryId, head.id);
  for (let index = 1; index < orderedIds.length; index += 1) {
    const previousId = orderedIds[index - 1]!;
    const currentId = orderedIds[index]!;
    const list = registry.list();
    const previousAt = list.findIndex(entry => entry.id === previousId);
    const currentAt = list.findIndex(entry => entry.id === currentId);
    if (previousAt < 0 || currentAt < 0 || currentAt > previousAt) continue;
    await insertBefore(currentId, list[previousAt + 1]?.id);
  }
};

const receiptMountsFor = (
  applied: AppliedWorkspaceBinding
): BindingReceiptMount[] => [
  ...applied.mounts.map(mount => ({
    mountRef: mount.mountRef,
    displayName: mount.displayName,
    dshWorkspaceId: mount.dshWorkspaceId,
    mode: mount.mode,
    readOnly: mount.readOnly,
    state: "bound" as const
  })),
  ...applied.failures.map(failure => ({
    mountRef: failure.mountRef,
    displayName: failure.displayName,
    mode: "unavailable",
    readOnly: true,
    state: "failed" as const,
    code: failure.code,
    message: failure.message
  }))
];

/**
 * Apply one validated binding document: materialize every Mount, bind each to a
 * DSH workspace, order them, drop registrations a previous DSH home left
 * behind, and publish a receipt the Host can read.
 * @param registry - live workspace registry.
 * @param binding - validated v1 binding document.
 * @returns the applied binding, including per-Mount failures.
 */
export const applyWorkspaceBinding = async (
  registry: DshWorkspaceRegistry,
  binding: WorkspaceBindingV1
): Promise<AppliedWorkspaceBinding> => {
  const mounted: AppliedMount[] = [];
  const failures: { mountRef: string; displayName: string; code: string; message: string }[] = [];
  const taken = new Set<string>();
  for (const mount of binding.mounts) {
    const materialized = await materializeMount(mount);
    if (!materialized.ok) {
      failures.push({
        mountRef: mount.mountRef,
        displayName: mount.displayName,
        code: materialized.code,
        message: materialized.message
      });
      logBinding("mount is unavailable", {
        mountRef: mount.mountRef,
        code: materialized.code,
        message: materialized.message
      });
      continue;
    }
    const title = uniqueTitle(mount.displayName, binding.title, taken);
    taken.add(title);
    const workspace = await bindAppFlowyWorkspaceAt(registry, {
      directory: materialized.value.directory,
      title,
      appflowyWorkspaceId: binding.workspaceRef,
      managedDirectory: materialized.value.managedDirectory
    });
    mounted.push({
      mountRef: mount.mountRef,
      displayName: mount.displayName,
      title: workspace.title,
      dshWorkspaceId: workspace.id,
      dshWorkspacePath: workspace.path,
      mode: materialized.value.mode,
      readOnly: mount.requestedMode === "read-only" || materialized.value.readOnly,
      managedDirectory: materialized.value.managedDirectory
    });
  }

  const activeMountRef = binding.activeMountRef;
  const ordered = [...mounted].sort((left, right) => {
    if (left.mountRef === activeMountRef) return -1;
    if (right.mountRef === activeMountRef) return 1;
    return 0;
  });
  await orderMountWorkspaces(registry, ordered.map(mount => mount.dshWorkspaceId));

  const keepPaths = new Set(mounted.map(mount => mount.dshWorkspacePath));
  const prune = await pruneLegacyWorkspaces(registry, {
    keepPaths,
    currentManagedRoot: appFlowyWorkspacesRoot(),
    force: process.env.MUSE_WORKSPACE_PRUNE_FORCE === "1",
    log: logBinding
  });

  const applied: AppliedWorkspaceBinding = {
    protocol: BINDING_PROTOCOL,
    bindingRevision: binding.bindingRevision,
    workspaceRef: binding.workspaceRef,
    title: binding.title,
    ...(activeMountRef === undefined ? {} : { activeMountRef }),
    mounts: ordered,
    failures,
    prunedWorkspaceIds: prune.removedIds,
    appliedAt: Date.now()
  };
  lastAppliedBinding = applied;
  for (const failure of failures) {
    publishWorkspaceBindingEvent("mount.unavailable", {
      workspaceRef: binding.workspaceRef,
      mountRef: failure.mountRef,
      displayName: failure.displayName,
      code: failure.code
    });
  }
  publishWorkspaceBindingEvent("binding.applied", {
    workspaceRef: binding.workspaceRef,
    bindingRevision: binding.bindingRevision,
    activeMountRef: applied.activeMountRef ?? null,
    mounts: ordered.map(mount => ({
      mountRef: mount.mountRef,
      displayName: mount.displayName,
      dshWorkspaceId: mount.dshWorkspaceId,
      readOnly: mount.readOnly,
      mode: mount.mode
    })),
    failures: failures.map(failure => failure.mountRef),
    prunedWorkspaceIds: [...prune.removedIds]
  });

  const primary = ordered.find(mount => mount.mountRef === activeMountRef) ?? ordered[0];
  if (lastBoundHint !== undefined && lastBoundHint.appflowyWorkspaceId !== binding.workspaceRef) {
    resetLastWorkspaceCatalog();
  }
  lastBoundHint = {
    appflowyWorkspaceId: binding.workspaceRef,
    title: binding.title,
    ...(primary === undefined || primary.managedDirectory
      ? {}
      : { projectRoot: primary.dshWorkspacePath })
  };
  try {
    await writeBindingReceipt({
      protocol: RECEIPT_PROTOCOL,
      bindingRevision: binding.bindingRevision,
      workspaceRef: binding.workspaceRef,
      appliedAt: Date.now(),
      mounts: receiptMountsFor(applied),
      prunedWorkspaceIds: prune.removedIds
    });
  } catch (error) {
    logBinding("receipt write failed", {
      error: error instanceof Error ? error.message : String(error)
    });
  }
  logBinding("binding applied", {
    workspaceRef: binding.workspaceRef,
    bindingRevision: binding.bindingRevision,
    mounts: ordered.map(mount => ({ mountRef: mount.mountRef, workspaceId: mount.dshWorkspaceId })),
    failures: failures.map(failure => failure.mountRef),
    pruned: prune.removedIds
  });
  return applied;
};

/**
 * Digest of one binding apply's inputs: the document bytes followed by the
 * name/size/mtime of every materialized locator, sorted so directory order does
 * not matter.
 * @param raw - the binding document as published.
 * @returns a hex digest comparable across watcher triggers.
 */
export const bindingSourceDigest = async (raw: string): Promise<string> => {
  const hash = createHash("sha256").update(raw);
  const directory = join(bindingsDir(), MATERIALIZED_DIR_NAME);
  let names: string[];
  try {
    names = (await readdir(directory)).filter(name => name.endsWith(".path")).sort();
  } catch {
    /* no locators materialized yet — the document alone is the signature */
    names = [];
  }
  for (const name of names) {
    try {
      const info = await stat(join(directory, name));
      hash.update(`\n${name}:${info.size}:${info.mtimeMs}`);
    } catch {
      /* a locator that vanished mid-read is a source change on the next trigger */
      hash.update(`\n${name}:missing`);
    }
  }
  return hash.digest("hex");
};

/**
 * Read and apply the published binding document.
 * @param registry - live workspace registry.
 * @returns the applied binding, `undefined` when the Host published none, or a
 * rejection when the document violates the contract.
 */
export const applyBindingFile = async (
  registry: DshWorkspaceRegistry
): Promise<AppliedWorkspaceBinding | undefined> => {
  let raw: string;
  try {
    raw = await readFile(bindingFilePath(), "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw error;
  }
  const parsed = parseBinding(raw);
  if (!parsed.ok) {
    logBinding("binding document rejected", { errors: parsed.errors });
    publishWorkspaceBindingEvent("binding.rejected", { errors: [...parsed.errors] });
    try {
      await writeBindingReceipt({
        protocol: RECEIPT_PROTOCOL,
        bindingRevision: -1,
        workspaceRef: "unknown",
        appliedAt: Date.now(),
        mounts: [],
        prunedWorkspaceIds: [],
        documentErrors: parsed.errors
      });
    } catch {
      /* the document error is already loud on stderr */
    }
    throw new BindingDocumentError(parsed.errors);
  }
  const source = await bindingSourceDigest(raw);
  if (source === lastAppliedSource && lastAppliedBinding !== undefined) return lastAppliedBinding;
  const applied = await applyWorkspaceBinding(registry, parsed.binding);
  lastAppliedSource = source;
  return applied;
};

/**
 * Re-bind from disk: the v1 document wins, the legacy hint is the v0.5
 * fallback. A rejected document is reported and the fallback still runs, so a
 * bad publish degrades to the previous binding instead of an empty Client.
 * @param registry - live workspace registry.
 * @returns the primary bound workspace, when any binding applied.
 */
export const refreshBindingsFromDisk = async (
  registry: DshWorkspaceRegistry
): Promise<DshWorkspace | undefined> => {
  let applied: AppliedWorkspaceBinding | undefined;
  try {
    applied = await applyBindingFile(registry);
  } catch (error) {
    if (!(error instanceof BindingDocumentError)) throw error;
    logBinding("falling back to the legacy hint", { reason: error.message });
  }
  if (applied !== undefined) {
    const primary = applied.mounts.find(mount => mount.mountRef === applied!.activeMountRef)
      ?? applied.mounts[0];
    if (primary !== undefined) return registry.get(primary.dshWorkspaceId);
  }
  return applyHintFile(registry);
};

let lastBoundHint: AppFlowyWorkspaceHint | undefined;

/** Last AppFlowy workspace successfully pinned on this Host (Web bind or hint file). */
export const getLastWorkspaceHint = (): AppFlowyWorkspaceHint | undefined => lastBoundHint;

/** Test helper: drop the in-memory bind so list APIs see NO_WORKSPACE. */
export const resetLastWorkspaceHint = (): void => {
  lastBoundHint = undefined;
  resetLastWorkspaceCatalog();
};

const persistHint = async (hint: AppFlowyWorkspaceHint): Promise<void> => {
  const path = hintFilePath();
  const body: Record<string, unknown> = {
    appflowyWorkspaceId: hint.appflowyWorkspaceId,
    title: hint.title
  };
  if (hint.updatedAt !== undefined) body.updatedAt = hint.updatedAt;
  if (hint.projectRoot !== undefined) body.projectRoot = hint.projectRoot;
  const next = JSON.stringify(body);
  try {
    if (await readFile(path, "utf8") === next) return;
  } catch {
    /* missing or unreadable — write */
  }
  await mkdir(dirname(path), { recursive: true });
  await writeFile(path, next);
};

export const applyWorkspaceHint = async (
  registry: DshWorkspaceRegistry,
  hint: AppFlowyWorkspaceHint
): Promise<DshWorkspace> => {
  if (lastBoundHint !== undefined && lastBoundHint.appflowyWorkspaceId !== hint.appflowyWorkspaceId) {
    resetLastWorkspaceCatalog();
  }
  const bound = await bindAppFlowyWorkspaceAt(registry, {
    directory: hint.projectRoot ?? workspaceDirForId(hint.appflowyWorkspaceId),
    title: hint.title,
    appflowyWorkspaceId: hint.appflowyWorkspaceId,
    managedDirectory: hint.projectRoot === undefined
  });
  lastBoundHint = hint;
  lastAppliedSource = undefined;
  const mountRef = `hint:${hint.appflowyWorkspaceId}`;
  lastAppliedBinding = {
    protocol: HINT_PROTOCOL,
    bindingRevision: 0,
    workspaceRef: hint.appflowyWorkspaceId,
    title: hint.title,
    ...(hint.projectRoot === undefined ? {} : { activeMountRef: mountRef }),
    mounts: [{
      mountRef,
      displayName: hint.title,
      title: bound.title,
      dshWorkspaceId: bound.id,
      dshWorkspacePath: bound.path,
      mode: hint.projectRoot === undefined ? "managed-scratch" : "host-path",
      readOnly: false,
      managedDirectory: hint.projectRoot === undefined
    }],
    failures: [],
    prunedWorkspaceIds: [],
    appliedAt: Date.now()
  };
  try {
    await persistHint(hint);
  } catch {
    /* bind already succeeded; hint file is best-effort for Host restart */
  }
  return bound;
};

export const applyHintFile = async (
  registry: DshWorkspaceRegistry
): Promise<DshWorkspace | undefined> => {
  let raw: string;
  try {
    raw = await readFile(hintFilePath(), "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw error;
  }
  const hint = parseHint(raw);
  if (hint === undefined) return undefined;
  return applyWorkspaceHint(registry, hint);
};

export const watchAppFlowyWorkspaceHint = (
  registry: DshWorkspaceRegistry,
  onError: (error: unknown) => void = () => undefined
): (() => void) => {
  const hint = hintFilePath();
  const directories = new Set([bindingsDir(), dirname(hint)]);
  const watched = new Set([BINDING_FILE_NAME, MATERIALIZED_DIR_NAME, basename(hint)]);
  for (const directory of directories) mkdirSync(directory, { recursive: true });
  let timer: ReturnType<typeof setTimeout> | undefined;
  const kick = (): void => {
    if (timer !== undefined) clearTimeout(timer);
    timer = setTimeout(() => {
      void refreshBindingsFromDisk(registry).catch(onError);
    }, 50);
  };
  const watchers: FSWatcher[] = [];
  for (const directory of directories) {
    watchers.push(
      watch(directory, { persistent: false }, (_event, filename) => {
        if (filename !== null && !watched.has(filename)) return;
        kick();
      })
    );
  }
  return () => {
    if (timer !== undefined) clearTimeout(timer);
    for (const watcher of watchers) watcher.close();
  };
};

export const name = "@muse/plugin-appflowy-workspace";
export const inject = ["workspaceRegistry"];

/**
 * Pin the Host Project Workspace Mounts at boot. The published v1 binding
 * document wins; the legacy v0.5 hint file is the fallback so an older Host
 * still works; with neither, the default AppFlowy directory keeps the Web
 * Client usable.
 * @param registry - live workspace registry.
 * @returns the primary bound DSH workspace.
 */
export const bindHostWorkspace = async (
  registry: DshWorkspaceRegistry
): Promise<DshWorkspace> => {
  const fromBinding = await refreshBindingsFromDisk(registry);
  if (fromBinding !== undefined) return fromBinding;
  return bindAppFlowyWorkspace(registry);
};

export const apply = async (ctx: Context): Promise<void> => {
  const registry = (ctx as HostContext).workspaceRegistry;
  if (registry === undefined) {
    throw new Error("DSH workspaceRegistry is required to bind the AppFlowy workspace");
  }
  await bindHostWorkspace(registry);
  const stop = watchAppFlowyWorkspaceHint(registry, error => {
    console.error("[muse-appflowy-workspace]", error);
  });
  ctx.effect(() => stop, "muse.appflowy.workspaceHintWatch");
  ctx.effect(() => applyReadOnlyMountGuard(ctx), "muse.appflowy.readOnlyMountGuard");
  ctx.effect(() => applyReadOnlyRootsGuard(ctx), "muse.appflowy.readOnlyRootsGuard");
};
