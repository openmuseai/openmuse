import { randomUUID } from "node:crypto";
import type { Session, SessionEvent } from "@deepseek-ai/dsh-session";
import {
  PresentationReceiptLedger,
  validatePresentationValue,
  type PresentationReceiptRef,
  type PresentationReceiptV2,
  type PresentationRequestRef,
  type PresentationRequestV2,
  type RouteAttemptRef
} from "@muse/contract-presentation";
import { canonicalizeJson } from "@muse/host-bridge";
import type { OpenResourceService } from "./service.js";
import type {
  PresentationChannel,
  PresentationInvocationSource,
  PresentationReplayState,
  RecentResourcePolicy,
  ResourceDiscoveryEvidence
} from "./types.js";

declare module "@deepseek-ai/dsh-session/types" {
  interface SessionEventMap {
    /** Authorized discovery evidence consumed by the narrow Agent presentation tool. */
    "muse/resource-discovered": ResourceDiscoveryEvidence;
    /** Exact format-neutral request committed before the Host side effect starts. */
    "muse/presentation-requested": {
      channel: PresentationChannel;
      request: PresentationRequestV2;
    };
    /** Terminal receipt used for replay and UI recovery; it is log-only. */
    "muse/presentation-terminal": {
      channel: PresentationChannel;
      receipt: PresentationReceiptV2;
    };
  }
}

const opaqueRefPattern = /^[A-Za-z0-9._~-]{1,128}$/u;

export const createPresentationRequestRef = (): PresentationRequestRef =>
  `preq.${randomUUID()}` as PresentationRequestRef;

export const recordResourceDiscovery = (
  session: Session,
  evidence: ResourceDiscoveryEvidence
): SessionEvent<"muse/resource-discovered"> => {
  if (!opaqueRefPattern.test(evidence.resourceRef)) throw new TypeError("resourceRef must be an opaque reference");
  if (evidence.sourceEventRef !== undefined && !opaqueRefPattern.test(evidence.sourceEventRef)) {
    throw new TypeError("sourceEventRef must be an opaque reference");
  }
  if (evidence.summary !== undefined && evidence.summary.length > 256) {
    throw new TypeError("resource discovery summary exceeds 256 characters");
  }
  // `Session.append` takes extra options only for surface event types; the
  // unknown-type skip marker is not an append-time parameter, so these Muse
  // records are appended as plain log-only events.
  return session.append("muse/resource-discovered", evidence);
};

export const recentResourceEvidence = (
  session: Session,
  resourceRef: string,
  policy: RecentResourcePolicy,
  now = Date.now()
): ResourceDiscoveryEvidence | undefined => {
  if (!Number.isSafeInteger(policy.maxAgeMs) || policy.maxAgeMs <= 0) throw new TypeError("maxAgeMs must be positive");
  if (!Number.isSafeInteger(policy.maxEventDistance) || policy.maxEventDistance <= 0) {
    throw new TypeError("maxEventDistance must be positive");
  }
  for (let index = session.events.length - 1; index >= 0; index -= 1) {
    const event = session.events[index];
    if (event === undefined) continue;
    if (session.events.length - event.seq > policy.maxEventDistance) return undefined;
    if (now - event.time > policy.maxAgeMs) return undefined;
    if (event.type === "muse/resource-discovered" && event.data.resourceRef === resourceRef) {
      return event.data;
    }
  }
  return undefined;
};

const failedReceipt = (request: PresentationRequestV2, error: unknown): PresentationReceiptV2 => ({
  protocol: "muse.presentation/receipt/v2",
  receiptRef: `prec.${randomUUID()}` as PresentationReceiptRef,
  requestRef: request.requestRef,
  attemptRef: `pattempt.${randomUUID()}` as RouteAttemptRef,
  completedAt: Date.now(),
  traceRef: `trace.${randomUUID()}`,
  result: "failed",
  errorCode: error instanceof Error && /^[A-Z][A-Z0-9_]{0,63}$/u.test((error as Error & { code?: string }).code ?? "")
    ? (error as Error & { code: string }).code
    : "PRESENTATION_PROVIDER_FAILED",
  retryable: true
});

/** Shared UI/Agent request path: append intent, execute once, append exactly one terminal receipt. */
export const requestPresentation = async (
  service: OpenResourceService,
  session: Session,
  requestValue: PresentationRequestV2,
  source: PresentationInvocationSource
): Promise<PresentationReceiptV2> => {
  const request = validatePresentationValue<PresentationRequestV2>("request", requestValue);
  session.append("muse/presentation-requested", { channel: source.channel, request });
  let receipt: PresentationReceiptV2;
  try {
    receipt = validatePresentationValue<PresentationReceiptV2>("receipt", await service.request(request, source));
    if (receipt.requestRef !== request.requestRef) throw new Error("Provider receipt requestRef mismatch");
  } catch (error) {
    receipt = failedReceipt(request, error);
  }
  session.append("muse/presentation-terminal", { channel: source.channel, receipt });
  return receipt;
};

export const replayPresentationState = (
  events: readonly SessionEvent[]
): PresentationReplayState => {
  const requests = new Map<string, PresentationRequestV2>();
  const ledger = new PresentationReceiptLedger();
  for (const event of events) {
    if (event.type === "muse/presentation-requested") {
      const request = validatePresentationValue<PresentationRequestV2>("request", event.data.request);
      const previous = requests.get(request.requestRef);
      if (previous !== undefined) {
        const before = canonicalizeJson(previous);
        const after = canonicalizeJson(request);
        if (before.length !== after.length || before.some((value, index) => value !== after[index])) {
          throw new Error(`presentation requestRef ${request.requestRef} has conflicting durable inputs`);
        }
      } else {
        requests.set(request.requestRef, request);
      }
    } else if (event.type === "muse/presentation-terminal") {
      ledger.record(validatePresentationValue<PresentationReceiptV2>("receipt", event.data.receipt));
    }
  }
  const requestList = [...requests.values()];
  const terminalReceipts = requestList.flatMap(request => {
    const receipt = ledger.get(request.requestRef);
    return receipt === undefined ? [] : [receipt];
  });
  return { requests: requestList, terminalReceipts };
};
