import { Context } from "@deepseek-ai/cordis";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import { describe, expect, it } from "vitest";
import type { PresentationReceiptV2, PresentationRequestV2 } from "@muse/contract-presentation";
import {
  OpenResourceService,
  recentResourceEvidence,
  recordResourceDiscovery,
  replayPresentationState,
  requestPresentation
} from "../src/index.js";

const request: PresentationRequestV2 = {
  protocol: "muse.presentation/request/v2",
  requestRef: "preq.test" as never,
  resourceRef: "resource.test" as never,
  disposition: "open",
  requestedMode: "view",
  placementHint: "current-window",
  cause: { kind: "agent-tool", sessionRef: "session.test" },
  requestedAt: 1
};

const receipt: PresentationReceiptV2 = {
  protocol: "muse.presentation/receipt/v2",
  receiptRef: "prec.test" as never,
  requestRef: request.requestRef,
  attemptRef: "pattempt.test" as never,
  completedAt: 2,
  traceRef: "trace.test",
  result: "opened",
  effectiveMode: "view",
  selectedAdapterRef: "viewer~1.0.0" as never,
  resourceRef: request.resourceRef,
  revision: "revision.test" as never,
  sessionRef: "engine.test" as never,
  surfaceInstanceRef: "surface.test" as never,
  warnings: []
};

class FakeService extends OpenResourceService {
  constructor(ctx: Context, private readonly fail = false) { super(ctx); }
  request(): Promise<PresentationReceiptV2> {
    if (this.fail) return Promise.reject(new Error("offline"));
    return Promise.resolve(receipt);
  }
  status(): Promise<never> { return Promise.reject(new Error("unused")); }
  cancel(): Promise<never> { return Promise.reject(new Error("unused")); }
}

describe("presentation journal", () => {
  it("records discovery and enforces both recency bounds", () => {
    const session = Session.create(SessionId("journal-discovery"));
    expect(() => recordResourceDiscovery(session, {
      resourceRef: "resource.test", source: "catalog", summary: "x".repeat(257)
    })).toThrow(/256/);
    recordResourceDiscovery(session, { resourceRef: "resource.test", source: "catalog" });
    expect(recentResourceEvidence(session, "resource.test", { maxAgeMs: 1_000, maxEventDistance: 2 }, Date.now()))
      .toMatchObject({ source: "catalog" });
    expect(recentResourceEvidence(session, "resource.test", { maxAgeMs: 1_000, maxEventDistance: 2 }, Date.now() + 2_000))
      .toBeUndefined();
    session.append("turn/start", { turn: 1 });
    session.append("turn/end", { turn: 1, reason: { kind: "completed" } });
    expect(recentResourceEvidence(session, "resource.test", { maxAgeMs: 1_000, maxEventDistance: 2 }, Date.now()))
      .toBeUndefined();
  });

  it("journals request before effect and terminal receipt after it, then replays", async () => {
    const ctx = new Context();
    const session = Session.create(SessionId("journal-success"));
    await expect(requestPresentation(new FakeService(ctx), session, request, {
      channel: "agent", sessionId: String(session.id), signal: new AbortController().signal
    })).resolves.toEqual(receipt);
    expect(session.events.map(event => event.type)).toEqual([
      "muse/presentation-requested", "muse/presentation-terminal"
    ]);
    // The vendored harness appends these as plain log-only events: the
    // unknown-type skip marker is a persisted-envelope field, not an
    // `append` option, so it is absent here.
    expect(session.events.every(event => event.ignorable === undefined)).toBe(true);
    session.append("muse/presentation-requested", { channel: "agent", request });
    session.append("muse/presentation-terminal", { channel: "agent", receipt });
    expect(replayPresentationState(structuredClone(session.events))).toEqual({
      requests: [request], terminalReceipts: [receipt]
    });
  });

  it("turns Provider failure into a durable, safe terminal receipt", async () => {
    const ctx = new Context();
    const session = Session.create(SessionId("journal-failure"));
    const result = await requestPresentation(new FakeService(ctx, true), session, request, {
      channel: "ui", sessionId: String(session.id), signal: new AbortController().signal
    });
    expect(result).toMatchObject({ result: "failed", errorCode: "PRESENTATION_PROVIDER_FAILED" });
    expect(replayPresentationState(session.events).terminalReceipts).toHaveLength(1);
  });
});
