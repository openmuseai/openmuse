import { createHash, randomUUID } from "node:crypto";
import { Service, type Context } from "@deepseek-ai/cordis";
import type { Session } from "@deepseek-ai/dsh-session";
import type {
  AnchorHintV1,
  PlacementHint,
  PresentationReceiptV2,
  PresentationRequestRef,
  PresentationRequestV2,
  RequestedMode,
  ResourceRef
} from "@muse/contract-presentation";
import {
  createPresentationRequestRef,
  replayPresentationState,
  requestPresentation,
  type OpenResourceService,
  type PresentationReplayState
} from "@muse/dsh-resource-presentation";

declare module "@deepseek-ai/cordis" {
  interface Context { resourceOpenClient: ResourceOpenClient; }
}

export type UiResourceEntry = "deliverable" | "mention" | "card";

export interface UiResourceOpenTarget {
  readonly session: Session;
  readonly resourceRef: ResourceRef;
  readonly sourceEventRef?: string;
  readonly requestedMode?: RequestedMode;
  readonly disposition?: "open" | "focus";
  readonly anchorHint?: AnchorHintV1;
  readonly placementHint?: PlacementHint;
  /** Scope hints only. They do not convey Host authority. */
  readonly actorScopeRef?: string;
  readonly workspaceScopeRef?: string;
  readonly signal?: AbortSignal;
}

export interface ResourceOpenClientConfig {
  readonly clock?: () => number;
  readonly requestRefFactory?: () => PresentationRequestRef;
}

const opaque = /^[A-Za-z0-9._~-]{1,128}$/u;

const projectedSessionRef = (value: string): string => {
  if (opaque.test(value)) return value;
  return `session.${createHash("sha256").update(value).digest("hex").slice(0, 32)}`;
};

const causeKind = (entry: UiResourceEntry): "dsh-deliverable" | "dsh-mention" | "dsh-card" =>
  entry === "deliverable" ? "dsh-deliverable" : entry === "mention" ? "dsh-mention" : "dsh-card";

export class ResourceOpenClient extends Service {
  private readonly clock: () => number;
  private readonly requestRefFactory: () => PresentationRequestRef;

  constructor(ctx: Context, config: ResourceOpenClientConfig = {}) {
    super(ctx, "resourceOpenClient");
    if (ctx.openResource === undefined) throw new Error("OpenResourceService Provider is required");
    this.clock = config.clock ?? Date.now;
    this.requestRefFactory = config.requestRefFactory ?? createPresentationRequestRef;
  }

  openDeliverable(target: UiResourceOpenTarget): Promise<PresentationReceiptV2> {
    return this.open("deliverable", target);
  }

  openMention(target: UiResourceOpenTarget): Promise<PresentationReceiptV2> {
    return this.open("mention", target);
  }

  openCard(target: UiResourceOpenTarget): Promise<PresentationReceiptV2> {
    return this.open("card", target);
  }

  recover(session: Session): PresentationReplayState {
    return replayPresentationState(session.events);
  }

  private open(entry: UiResourceEntry, target: UiResourceOpenTarget): Promise<PresentationReceiptV2> {
    if (!opaque.test(target.resourceRef)) throw new TypeError("resourceRef must be an opaque reference");
    if (target.sourceEventRef !== undefined && !opaque.test(target.sourceEventRef)) {
      throw new TypeError("sourceEventRef must be an opaque reference");
    }
    const request: PresentationRequestV2 = {
      protocol: "muse.presentation/request/v2",
      requestRef: this.requestRefFactory(),
      resourceRef: target.resourceRef,
      disposition: target.disposition ?? "open",
      requestedMode: target.requestedMode ?? "prefer-edit",
      ...(target.anchorHint === undefined ? {} : { anchorHint: target.anchorHint }),
      placementHint: target.placementHint ?? "current-window",
      cause: {
        kind: causeKind(entry),
        sessionRef: projectedSessionRef(String(target.session.id)),
        ...(target.sourceEventRef === undefined ? {} : { eventRef: target.sourceEventRef })
      },
      requestedAt: this.clock()
    };
    return requestPresentation(this.ctx.openResource, target.session, request, {
      channel: "ui",
      sessionId: String(target.session.id),
      ...(target.actorScopeRef === undefined ? {} : { actorScopeRef: target.actorScopeRef }),
      ...(target.workspaceScopeRef === undefined ? {} : { workspaceScopeRef: target.workspaceScopeRef }),
      signal: target.signal ?? new AbortController().signal
    });
  }
}

export const createUiResourceOpenPlugin = (config: ResourceOpenClientConfig = {}) => ({
  name: "muse-client-ui-resource-open",
  inject: ["openResource"] as const,
  apply(ctx: Context): void { new ResourceOpenClient(ctx, config); }
});

const plugin = createUiResourceOpenPlugin({ requestRefFactory: () => `preq.${randomUUID()}` as PresentationRequestRef });
export const name = plugin.name;
export const inject = plugin.inject;
export const apply = plugin.apply;
