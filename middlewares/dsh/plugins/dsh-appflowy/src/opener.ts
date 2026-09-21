/**
 * Muse host opener: the DSH-side seam that makes "click a produced file in the
 * panel" reach the unified Muse resource path.
 *
 * `ui-deliverables` renders each turn's produced files and `ui-chat` implements
 * the click as a Remote call to `session.openWorkspacePath`, which the Session
 * Controller answers through the `openPath`/`canOpenPath` internals the
 * launcher normally fills with the platform desktop opener
 * (`SessionControllerInternals`). This plugin supplies those two fields with a
 * Muse implementation instead: the path is resolved inside the applied binding,
 * the Host mints an opaque `resourceRef` for it, and the presentation is
 * dispatched through the UI consumer (`ctx.resourceOpenClient`) so the request
 * is logged and the receipt is recoverable.
 *
 * A failure is never silent: `openWorkspacePath` wraps whatever `openPath`
 * throws, and the chat view renders that message in its file-open dialog, so
 * every refusal here raises an error whose text starts with its `reasonCode`.
 */
import type { Context } from "@deepseek-ai/cordis";
import type { Session } from "@deepseek-ai/dsh-session";
import type { PresentationReceiptV2, RequestedMode } from "@muse/contract-presentation";
import { getAppliedWorkspaceBinding, isInsideDirectory, mountRelativePath } from "@muse/plugin-appflowy-workspace";
import { createHostResourceLocator, type HostResourceLocator } from "./locator.js";
import {
  isOpenedReceipt,
  museOpenError,
  planOpenIntent,
  presentationRequestOf,
  recordOpenDiscovery,
  terminalReceipt,
  terminalStatusOf,
  TARGET_OPEN_TIMEOUT_MS,
  withDeadline,
  type OpenIntentPlan,
  type PanelOpenResource,
  type UiResourceEntry
} from "./open-intent.js";

/** Loader row name of the opener plugin. */
export const name = "muse-appflowy-opener";

/** Services the opener needs before it may replace the native opener. */
export const inject = ["sessionController", "sessions", "museHost"] as const;

/** Session surface the opener reads; a `@deepseek-ai/dsh-session` Session store. */
interface OpenerSessions {
  list(): readonly Session[];
  get(id: string): Session | undefined;
}

/** Target shape accepted by the UI consumer service. */
export interface UiResourceOpenTarget {
  readonly session: Session;
  readonly resourceRef: string;
  readonly requestedMode?: RequestedMode;
  readonly disposition?: "open" | "focus";
  readonly anchorHint?: { readonly provider: string; readonly value: unknown };
  readonly workspaceScopeRef?: string;
  readonly signal?: AbortSignal;
}

/**
 * Narrow projection of `ctx.resourceOpenClient`. The opener only needs the
 * three UI entries; the concrete class also serves `recover()`.
 */
export interface UiResourceOpenConsumer {
  openDeliverable(target: UiResourceOpenTarget): Promise<PresentationReceiptV2>;
  openMention(target: UiResourceOpenTarget): Promise<PresentationReceiptV2>;
  openCard(target: UiResourceOpenTarget): Promise<PresentationReceiptV2>;
}

/** The two Session Controller internals this plugin takes over. */
export interface SessionPathOpenerSeam {
  openPath?: (path: string, signal: AbortSignal) => Promise<void>;
  canOpenPath?: () => boolean;
}

/** Everything one path open needs from the services around it. */
export interface MusePathOpenerDeps {
  readonly sessions: OpenerSessions;
  readonly locate?: HostResourceLocator | undefined;
  readonly consumer?: UiResourceOpenConsumer | undefined;
  readonly openResource?: PanelOpenResource | undefined;
  readonly entry?: UiResourceEntry;
}

const lastEventTime = (session: Session): number => {  const events = session.events;
  for (let index = events.length - 1; index >= 0; index -= 1) {
    const event = events[index];
    if (event !== undefined) return event.time;
  }
  return 0;
};

/**
 * Pick the Session the click belongs to. The Remote call carries no session
 * identity, so the opener uses the binding: the most recently active live
 * Session whose workspace holds the resolution, else the most recently active
 * live Session.
 * @param sessions - live Session store.
 * @param workspacePath - resolved Mount directory the target lives in.
 * @returns the Session to log and scope the presentation with, if any.
 */
export const selectOpenSession = (
  sessions: OpenerSessions,
  workspacePath: string | undefined
): Session | undefined => {
  const live = sessions.list();
  const before = workspacePath === undefined
    ? []
    : live.filter(session => {
      const cwd = session.header.cwd;
      return cwd !== undefined && (cwd === workspacePath || isInsideDirectory(cwd, workspacePath));
    });
  const candidates = before.length > 0 ? before : live;
  let selected: Session | undefined;
  for (const session of candidates) {
    if (selected === undefined || lastEventTime(session) > lastEventTime(selected)) selected = session;
  }
  return selected;
};

const dispatchThroughConsumer = async (
  consumer: UiResourceOpenConsumer,
  plan: OpenIntentPlan,
  session: Session,
  signal: AbortSignal
): Promise<unknown> => {
  const target: UiResourceOpenTarget = {
    session,
    resourceRef: plan.resourceRef,
    requestedMode: plan.disposition,
    disposition: "open",
    ...(plan.anchorHint === undefined ? {} : { anchorHint: plan.anchorHint }),
    workspaceScopeRef: plan.dshWorkspaceId,
    signal
  };
  if (plan.entry === "mention") return consumer.openMention(target);
  if (plan.entry === "card") return consumer.openCard(target);
  return consumer.openDeliverable(target);
};

/**
 * Open one workspace path through the Muse resource path.
 * @param path - device path the chat view resolved from the click.
 * @param deps - services and seams the open needs.
 * @param signal - cancellation owned by the Remote carrier.
 * @returns nothing; the presentation receipt is logged by the consumer.
 * @throws {@link MuseOpenError} carrying the reason code the UI must show.
 */
export const openPathThroughMuse = async (
  path: string,
  deps: MusePathOpenerDeps,
  signal: AbortSignal
): Promise<void> => {
  // Minting an opaque ref is refused without an invocation identity, so pick
  // the session that owns this path before planning — not after.
  const mountRootOfPath = getAppliedWorkspaceBinding()?.mounts
    .find(mount => mountRelativePath(mount.dshWorkspacePath, path) !== undefined)?.dshWorkspacePath;
  const sessionOfPath = selectOpenSession(deps.sessions, mountRootOfPath);
  const outcome = await planOpenIntent(
    { path, disposition: "view", entry: deps.entry ?? "deliverable" },
    {
      ...(deps.locate === undefined ? {} : { locate: () => deps.locate }),
      ...(sessionOfPath === undefined ? {} : { identity: { sessionId: String(sessionOfPath.id) } }),
      signal
    }
  );
  if (!outcome.ok) throw museOpenError(outcome.error, outcome.message);
  const plan = outcome.plan;
  const mountRoot = getAppliedWorkspaceBinding()?.mounts
    .find(mount => mount.mountRef === plan.mountRef)?.dshWorkspacePath;
  const session = sessionOfPath ?? selectOpenSession(deps.sessions, mountRoot);
  if (session === undefined) {
    throw museOpenError("NO_SESSION_SCOPE", "no live DSH Session is attached to this Project Workspace");
  }
  if (deps.consumer === undefined && deps.openResource === undefined) {
    throw museOpenError("HOST_UNAVAILABLE", "the Muse presentation provider is not composed");
  }
  recordOpenDiscovery(session, plan);
  let answer: unknown;
  try {
    const dispatch = deps.consumer === undefined
      ? deps.openResource!.request(presentationRequestOf(plan, { sessionRef: String(session.id) }), {
        channel: "ui",
        sessionId: String(session.id),
        workspaceScopeRef: plan.dshWorkspaceId,
        signal
      })
      : dispatchThroughConsumer(deps.consumer, plan, session, signal);
    answer = await withDeadline(dispatch, TARGET_OPEN_TIMEOUT_MS, "HOST_TIMEOUT");
  } catch (error) {
    const code = error !== null && typeof error === "object" && typeof (error as { code?: unknown }).code === "string"
      && /^[A-Z][A-Z0-9_]{0,63}$/u.test((error as { code: string }).code)
      ? (error as { code: string }).code
      : "HOST_INVOCATION_FAILED";
    throw museOpenError(code, error instanceof Error ? error.message : String(error));
  }
  const status = terminalStatusOf(answer);
  const receipt = terminalReceipt(plan.intentRef, status.status, plan.disposition, {
    mountRef: plan.mountRef,
    displayName: plan.displayName,
    resourceRef: plan.resourceRef,
    ...(status.reasonCode === undefined ? {} : { reasonCode: status.reasonCode })
  });
  if (!isOpenedReceipt(receipt)) {
    throw museOpenError(
      receipt.reasonCode ?? "PRESENTATION_FAILED",
      `the Host did not present ${plan.displayName} (${receipt.status})`
    );
  }
};

/**
 * Replace the native path opener with the Muse one, restoring the previous
 * internals when the plugin unloads.
 * @param ctx - Host context owning the Session Controller.
 * @returns a disposer restoring the previous opener internals.
 */
export const installMusePathOpener = (
  ctx: Context,
  resolveDeps: () => MusePathOpenerDeps
): (() => void) => {
  const controller = optionalService<SessionPathOpenerSeam>(ctx, "sessionController");
  if (controller === undefined || typeof controller.openPath !== "function") {
    throw new Error("MUSE_PATH_OPENER_SEAM_UNAVAILABLE: session-controller exposes no openPath to replace");
  }
  const previousOpenPath = controller.openPath;
  const previousCanOpenPath = controller.canOpenPath;
  controller.openPath = (path: string, signal: AbortSignal): Promise<void> =>
    openPathThroughMuse(path, resolveDeps(), signal);
  controller.canOpenPath = (): boolean => true;
  return () => {
    controller.openPath = previousOpenPath;
    if (previousCanOpenPath === undefined) delete controller.canOpenPath;
    else controller.canOpenPath = previousCanOpenPath;
  };
};

const optionalService = <T>(ctx: Context, name: string): T | undefined => {
  const value = ctx.get(name) as T | null | undefined;
  return value === null || value === undefined ? undefined : value;
};

/**
 * Plugin entry: install the opener once the Session Controller, the Session
 * store and the Host bridge are up.
 * @param ctx - Host context.
 */
export const apply = (ctx: Context): void => {
  const sessions = optionalService<OpenerSessions>(ctx, "sessions");
  if (sessions === undefined) throw new Error("MUSE_PATH_OPENER_SEAM_UNAVAILABLE: ctx.sessions is required");
  const locator = optionalService<HostResourceLocator>(ctx, "resourceLocator")
    ?? createHostResourceLocator(ctx);
  const deps = (): MusePathOpenerDeps => ({
    sessions,
    locate: locator,
    consumer: optionalService<UiResourceOpenConsumer>(ctx, "resourceOpenClient"),
    openResource: optionalService<PanelOpenResource>(ctx, "openResource")
  });
  const uninstall = installMusePathOpener(ctx, deps);
  ctx.effect(() => uninstall, "muse.appflowy.pathOpener");
};
