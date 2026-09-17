import { readFileSync } from "node:fs";
import { Context } from "@deepseek-ai/cordis";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import { describe, expect, it } from "vitest";
import type { PresentationReceiptV2, PresentationRequestV2 } from "@muse/contract-presentation";
import { OpenResourceService } from "@muse/dsh-resource-presentation";
import { ResourceOpenClient } from "../src/index.js";

class FakeOpenResource extends OpenResourceService {
  readonly requests: PresentationRequestV2[] = [];
  constructor(ctx: Context) { super(ctx); }
  request(request: PresentationRequestV2): Promise<PresentationReceiptV2> {
    this.requests.push(request);
    return Promise.resolve({
      protocol: "muse.presentation/receipt/v2",
      receiptRef: `prec.${request.requestRef}` as never,
      requestRef: request.requestRef,
      attemptRef: `attempt.${request.requestRef}` as never,
      completedAt: 43,
      traceRef: `trace.${request.requestRef}`,
      result: "opened",
      effectiveMode: "view",
      selectedAdapterRef: "viewer~1.0.0" as never,
      resourceRef: request.resourceRef,
      revision: "revision.1" as never,
      sessionRef: "engine.1" as never,
      surfaceInstanceRef: "surface.1" as never,
      warnings: []
    });
  }
  status(): Promise<never> { return Promise.reject(new Error("unused")); }
  cancel(): Promise<never> { return Promise.reject(new Error("unused")); }
}

describe("ResourceOpenClient", () => {
  it("normalizes deliverable, mention and card through one intent path", async () => {
    const ctx = new Context();
    const provider = new FakeOpenResource(ctx);
    let next = 0;
    const client = new ResourceOpenClient(ctx, {
      clock: () => 42,
      requestRefFactory: () => `preq.${++next}` as never
    });
    const session = Session.create(SessionId("session.ui"));
    const target = { session, resourceRef: "resource.shared" as never };
    await client.openDeliverable(target);
    await client.openMention(target);
    await client.openCard(target);
    const actual = provider.requests.map((request, index) => ({
      entry: ["deliverable", "mention", "card"][index],
      cause: request.cause.kind,
      resourceRef: request.resourceRef,
      requestedMode: request.requestedMode,
      placementHint: request.placementHint
    }));
    const fixture = JSON.parse(readFileSync(new URL("../fixtures/ui-intents.snapshot.json", import.meta.url), "utf8"));
    expect(actual).toEqual(fixture);
    expect(JSON.stringify(provider.requests)).not.toMatch(/path|extension|engineId|handle|token/iu);
    expect(session.events.filter(event => event.type === "muse/presentation-requested")).toHaveLength(3);
    expect(session.events.filter(event => event.type === "muse/presentation-terminal")).toHaveLength(3);
    expect(client.recover(session).terminalReceipts).toHaveLength(3);
    await ctx.fiber.dispose();
  });

  it("fails immediately without an OpenResourceService Provider", () => {
    const ctx = new Context();
    expect(() => new ResourceOpenClient(ctx)).toThrow(/Provider is required/);
  });

  it("rejects path-shaped or non-opaque identifiers before the Provider", () => {
    const ctx = new Context(); new FakeOpenResource(ctx);
    const client = new ResourceOpenClient(ctx);
    const session = Session.create(SessionId("session.bad"));
    expect(() => client.openCard({ session, resourceRef: "/tmp/secret.docx" as never })).toThrow(/opaque/);
  });
});
