/**
 * The one implementation of "open this binding-scoped target" (RLO-02/RLO-03):
 * resolve against the applied Project Workspace binding, turn the resolution
 * into an opaque Host-minted `resourceRef`, and map whatever the presentation
 * seam answers into exactly one terminal receipt.
 *
 * Two callers share it: the panel ingress (`POST /muse/v1/target.open`) and the
 * Muse host opener that replaces the native desktop opener for paths clicked in
 * the DSH panel (`./opener.ts`). Neither may dispatch a device path, and neither
 * may mint a ref of its own — the Host owns ref minting (`./locator.ts`), so a
 * Host that cannot mint one produces a readable `reasonCode` instead of a
 * path-shaped presentation request.
 */
import { randomUUID } from "node:crypto";
import type { Session } from "@deepseek-ai/dsh-session";
import type { AnchorHintV1, PresentationRequestV2 } from "@muse/contract-presentation";
import { recordResourceDiscovery } from "@muse/dsh-resource-presentation";
import {
  isOpaqueResourceRef,
  mountRelativeAnchor,
  mountRelativePath,
  resolveWithinBinding,
  type AppliedMount,
  type BindingAccess,
  type BindingAccessVia
} from "@muse/plugin-appflowy-workspace";
import type { HostResourceLocator } from "./locator.js";
import { ResourceLocateError } from "./locator.js";

/** Largest accepted `/muse/v1/workspace/active` body. */
export const MAX_PANEL_BODY_BYTES = 4 * 1024;

/** Deadline for one open intent, covering resolution, minting and dispatch. */
export const TARGET_OPEN_TIMEOUT_MS = 5_000;

/** Protocol tag of the panel's terminal receipt. */
export const OPEN_INTENT_PROTOCOL = "muse.presentation-intent-result/v2";

/** Anchor provider used when a caller supplies a free-form anchor value. */
export const CALLER_ANCHOR_PROVIDER = "muse.anchor/v1";

/** Terminal statuses of `muse.presentation-intent-result/v2`. */
export type TerminalStatus =
  | "opened" | "focused" | "fallback" | "rejected" | "stale"
  | "not-found" | "unsupported" | "conflict" | "timed-out" | "failed";

/** UI entry kinds the presentation consumer distinguishes. */
export type UiResourceEntry = "deliverable" | "mention" | "card";

/** The presentation consumer a resolved intent is dispatched through. */
export interface PanelOpenResource {
  request(request: unknown, source: unknown): Promise<unknown>;
}

/** Optional services the panel ingress reads at request time. */
export interface PanelRouteServices {
  readonly openResource?: () => PanelOpenResource | undefined;
  readonly locate?: () => HostResourceLocator | undefined;
  readonly session?: (sessionId: string) => Session | undefined;
}

/** One terminal receipt for an open intent; exactly one per `intentRef`. */
export interface OpenIntentReceipt {
  readonly protocol: typeof OPEN_INTENT_PROTOCOL;
  readonly intentRef: string;
  readonly status: TerminalStatus;
  readonly adapterId: string;
  readonly effectiveDisposition: "view" | "edit";
  readonly reasonCode?: string;
  readonly completedAt: number;
  readonly mountRef?: string;
  readonly displayName?: string;
  /** Opaque Host-minted ref, so the panel can reuse the same resource. */
  readonly resourceRef?: string;
}

/**
 * Build one terminal receipt.
 * @param intentRef - identity of the intent this receipt closes.
 * @param status - terminal status.
 * @param effectiveDisposition - mode the intent was admitted with.
 * @param extra - optional scope and reason fields.
 * @returns the receipt value.
 */
export const terminalReceipt = (
  intentRef: string,
  status: TerminalStatus,
  effectiveDisposition: "view" | "edit",
  extra: {
    readonly reasonCode?: string;
    readonly mountRef?: string;
    readonly displayName?: string;
    readonly resourceRef?: string;
  } = {}
): OpenIntentReceipt => ({
  protocol: OPEN_INTENT_PROTOCOL,
  intentRef,
  status,
  adapterId: "muse.panel.target-open",
  effectiveDisposition,
  completedAt: Date.now(),
  ...extra
});

/** Terminal statuses that mean the Host really opened something. */
export const OPEN_SUCCESS_STATUSES: readonly TerminalStatus[] = ["opened", "focused", "fallback"];

/**
 * Whether a receipt reports a presented resource.
 * @param receipt - receipt to inspect.
 * @returns true for opened, focused or fallback.
 */
export const isOpenedReceipt = (receipt: OpenIntentReceipt): boolean =>
  OPEN_SUCCESS_STATUSES.includes(receipt.status);

/**
 * Map either answer shape onto a terminal status: the Host bridge's
 * `{ result, reasonCodes }` answer, or a v2 receipt the UI consumer produced.
 * @param value - presentation answer.
 * @returns the terminal status plus the reason code that must stay readable.
 */
export const terminalStatusOf = (
  value: unknown
): { readonly status: TerminalStatus; readonly reasonCode: string | undefined } => {
  if (value === null || typeof value !== "object") return { status: "failed", reasonCode: "NO_RECEIPT" };
  const answer = value as { protocol?: unknown; result?: unknown; reasonCodes?: unknown; errorCode?: unknown };
  if (answer.protocol === "muse.presentation/receipt/v2") {
    const reasonCode = typeof answer.errorCode === "string" && answer.errorCode.length > 0
      ? answer.errorCode
      : undefined;
    switch (answer.result) {
      case "opened": return { status: "opened", reasonCode };
      case "focused": return { status: "focused", reasonCode };
      case "fallback": return { status: "fallback", reasonCode };
      case "unsupported": return { status: "unsupported", reasonCode };
      case "cancelled": return { status: "rejected", reasonCode };
      case "denied": return { status: "rejected", reasonCode };
      default: return { status: "failed", reasonCode };
    }
  }
  const reasonCode = Array.isArray(answer.reasonCodes) && typeof answer.reasonCodes[0] === "string"
    ? answer.reasonCodes[0]
    : undefined;
  switch (answer.result) {
    case "opened": return { status: "opened", reasonCode };
    case "focused": return { status: "focused", reasonCode };
    case "fallback": return { status: "fallback", reasonCode };
    case "unsupported": return { status: "unsupported", reasonCode };
    case "cancelled": return { status: "rejected", reasonCode };
    case "denied": return { status: "rejected", reasonCode };
    default: return { status: "failed", reasonCode };
  }
};

/** One resolved, dispatchable open intent. */
export interface OpenIntentPlan {
  readonly intentRef: string;
  readonly via: BindingAccessVia;
  readonly entry: UiResourceEntry;
  readonly mountRef: string;
  readonly displayName: string;
  readonly dshWorkspaceId: string;
  readonly disposition: "view" | "edit";
  /** Opaque, Host-minted. The only identity that crosses into the request. */
  readonly resourceRef: string;
  /** Mount-relative POSIX path of the target; empty for the Mount root. */
  readonly relativePath: string;
  readonly anchorHint?: AnchorHintV1;
}

/** A refused intent: the caller reports `error` and the receipt to the user. */
export interface OpenIntentRefusal {
  readonly ok: false;
  readonly status: number;
  readonly error: string;
  readonly message: string;
  readonly via?: BindingAccessVia;
  readonly mountRef?: string;
  readonly displayName?: string;
  readonly receipt: OpenIntentReceipt;
}

/** Planning either produced a dispatchable intent or a readable refusal. */
export type OpenIntentOutcome =
  | { readonly ok: true; readonly plan: OpenIntentPlan }
  | OpenIntentRefusal;

/**
 * DSH-side invocation identity of one open request. The Host bridge projects
 * this into an opaque `sessionRef`; a request that names neither a session nor
 * an agent cannot be admitted, so a caller that knows one must supply it.
 */
export interface OpenIntentIdentity {
  readonly sessionId?: string;
  readonly agentId?: string;
  readonly turn?: number;
  readonly step?: number;
  readonly toolCallId?: string;
}

/** What planning needs from its caller. */
export interface OpenIntentDeps {
  /** Host ref-minting seam; absent means the intent fails visibly. */
  readonly locate?: () => HostResourceLocator | undefined;
  /**
   * Who asked. Without a session or an agent the ref-minting call is refused
   * by the bridge (`DSH invocation source must identify a session or agent`),
   * which the refusal maps to a readable reason code.
   */
  readonly identity?: OpenIntentIdentity;
  readonly signal?: AbortSignal;
  readonly intentRefFactory?: () => string;
}

/** Failure carrying the reason code the UI must show. */
export class MuseOpenError extends Error {
  /** Detail without the reason-code prefix. */
  readonly detail: string;
  constructor(readonly code: string, detail: string) {
    super(`${code}: ${detail}`);
    this.name = "MuseOpenError";
    this.detail = detail;
  }
}

const nonEmptyString = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim().length > 0 ? value : undefined;

const entryOf = (value: unknown): UiResourceEntry =>
  value === "mention" || value === "card" ? value : "deliverable";

const reasonCodeOf = (error: unknown): string => {
  if (error !== null && typeof error === "object") {
    const code = (error as { reasonCode?: unknown; code?: unknown }).reasonCode
      ?? (error as { code?: unknown }).code;
    if (typeof code === "string" && /^[A-Z][A-Z0-9_]{0,63}$/u.test(code)) return code;
  }
  return "HOST_LOCATOR_FAILED";
};

const messageOf = (error: unknown): string => {
  if (error instanceof ResourceLocateError) return error.detail;
  return error instanceof Error ? error.message : String(error);
};

const refusalOf = (
  intentRef: string,
  status: number,
  code: string,
  message: string,
  access: {
    readonly via?: BindingAccessVia;
    readonly mountRef?: string;
    readonly displayName?: string;
    readonly disposition?: "view" | "edit";
    readonly resourceRef?: string;
  } = {}
): OpenIntentRefusal => ({
  ok: false,
  status,
  error: code,
  message,
  ...(access.via === undefined ? {} : { via: access.via }),
  ...(access.mountRef === undefined ? {} : { mountRef: access.mountRef }),
  ...(access.displayName === undefined ? {} : { displayName: access.displayName }),
  receipt: terminalReceipt(intentRef, "unsupported", access.disposition ?? "view", {
    reasonCode: code,
    ...(access.mountRef === undefined ? {} : { mountRef: access.mountRef }),
    ...(access.displayName === undefined ? {} : { displayName: access.displayName }),
    ...(access.resourceRef === undefined ? {} : { resourceRef: access.resourceRef })
  })
});

const anchorOf = (input: Record<string, unknown>, locator: { mountRef: string; path: string }): AnchorHintV1 | undefined => {
  if (input.anchor !== undefined) {
    return { provider: CALLER_ANCHOR_PROVIDER, value: input.anchor as AnchorHintV1["value"] };
  }
  return locator.path.length === 0 ? undefined : mountRelativeAnchor(locator);
};

/**
 * Resolve, mint and describe one open intent.
 * @param input - panel or opener request fields; unknown members are ignored.
 * @param deps - Host ref-minting seam and cancellation.
 * @returns a dispatchable plan, or the refusal the caller must report.
 */
export const planOpenIntent = async (
  input: Record<string, unknown>,
  deps: OpenIntentDeps = {}
): Promise<OpenIntentOutcome> => {
  const intentRef = deps.intentRefFactory?.() ?? `intent.${randomUUID()}`;
  const entry = entryOf(input.entry);
  const access: BindingAccess = await resolveWithinBinding(input);
  if (!access.ok) {
    return {
      ok: false,
      status: access.status,
      error: access.code,
      message: access.message,
      receipt: terminalReceipt(intentRef, "rejected", "view", { reasonCode: access.code })
    };
  }
  const mount: AppliedMount = access.mount;
  const scope = { mountRef: mount.mountRef, displayName: mount.displayName };
  const base = { via: access.via, disposition: access.disposition, ...scope };
  const requestedRef = nonEmptyString(input.resourceRef);

  if (access.via === "resource-ref" && isOpaqueResourceRef(requestedRef)) {
    return {
      ok: true,
      plan: {
        intentRef,
        via: access.via,
        entry,
        mountRef: mount.mountRef,
        displayName: mount.displayName,
        dshWorkspaceId: mount.dshWorkspaceId,
        disposition: access.disposition,
        resourceRef: requestedRef,
        relativePath: ""
      }
    };
  }

  const locator = deps.locate?.();
  if (locator === undefined) {
    return refusalOf(
      intentRef,
      200,
      "HOST_LOCATOR_UNAVAILABLE",
      "no Muse resource locator is composed, so an opaque resourceRef cannot be minted",
      base
    );
  }
  const relativePath = access.via === "mount-ref"
    ? ""
    : mountRelativePath(mount.dshWorkspacePath, access.entryPath) ?? "";
  const signal = deps.signal ?? AbortSignal.timeout(TARGET_OPEN_TIMEOUT_MS);
  let located: { resourceRef: string; displayName?: string };
  try {
    located = await locator.locate(
      { mountRef: mount.mountRef, relativePath, disposition: access.disposition },
      {
        workspaceScopeRef: mount.dshWorkspaceId,
        ...(deps.identity?.sessionId === undefined ? {} : { sessionId: deps.identity.sessionId }),
        ...(deps.identity?.agentId === undefined ? {} : { agentId: deps.identity.agentId }),
        ...(deps.identity?.turn === undefined ? {} : { turn: deps.identity.turn }),
        ...(deps.identity?.step === undefined ? {} : { step: deps.identity.step }),
        ...(deps.identity?.toolCallId === undefined ? {} : { toolCallId: deps.identity.toolCallId }),
        signal
      }
    );
  } catch (error) {
    return refusalOf(intentRef, 200, reasonCodeOf(error), messageOf(error), base);
  }
  const anchorHint = anchorOf(input, { mountRef: mount.mountRef, path: relativePath });
  return {
    ok: true,
    plan: {
      intentRef,
      via: access.via,
      entry,
      mountRef: mount.mountRef,
      displayName: located.displayName ?? mount.displayName,
      dshWorkspaceId: mount.dshWorkspaceId,
      disposition: access.disposition,
      resourceRef: located.resourceRef,
      relativePath,
      ...(anchorHint === undefined ? {} : { anchorHint })
    }
  };
};

/**
 * Build the v2 request one plan dispatches. Only the opaque ref, the Mount
 * scope and an optional mount-relative anchor cross this boundary.
 * @param plan - resolved intent.
 * @param options - cause identity and clock.
 * @returns a v2 presentation request.
 */
export const presentationRequestOf = (
  plan: OpenIntentPlan,
  options: { readonly sessionRef?: string; readonly clock?: () => number } = {}
): PresentationRequestV2 => ({
  protocol: "muse.presentation/request/v2",
  requestRef: plan.intentRef as PresentationRequestV2["requestRef"],
  resourceRef: plan.resourceRef as PresentationRequestV2["resourceRef"],
  disposition: "open",
  requestedMode: plan.disposition,
  ...(plan.anchorHint === undefined ? {} : { anchorHint: plan.anchorHint }),
  placementHint: "current-window",
  cause: {
    kind: "user",
    ...(options.sessionRef === undefined ? {} : { sessionRef: options.sessionRef })
  },
  requestedAt: (options.clock ?? Date.now)()
});

/**
 * Record that the panel presented a resource, so the Agent's narrow
 * `present_resource` tool can present the same opaque ref in this Session.
 * @param session - Session the presentation belongs to.
 * @param plan - resolved intent that was presented.
 */
export const recordOpenDiscovery = (session: Session, plan: OpenIntentPlan): void => {
  recordResourceDiscovery(session, {
    resourceRef: plan.resourceRef,
    source: plan.entry,
    summary: plan.displayName.slice(0, 256)
  });
};

/**
 * Bound one dispatch by the intent deadline, naming the timeout in the code.
 * @param operation - dispatch to bound.
 * @param timeoutMs - deadline in milliseconds.
 * @param code - reason code reported on timeout.
 * @returns the operation result, or a thrown {@link MuseOpenError} on timeout.
 */
export const withDeadline = async <T>(
  operation: Promise<T>,
  timeoutMs: number,
  code: string
): Promise<T> => {
  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new MuseOpenError(code, "the Host did not answer before the deadline")), timeoutMs);
    timer.unref?.();
  });
  try {
    return await Promise.race([operation, timeout]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
};

/**
 * Build the failure one refused or unopened intent raises, so a caller that
 * rejects with it (the Remote path opener) shows the reason code verbatim.
 * @param code - reason code.
 * @param message - human-readable detail.
 * @returns an error whose `code` and message both carry the reason.
 */
export const museOpenError = (code: string, message: string): MuseOpenError =>
  new MuseOpenError(code, message);
