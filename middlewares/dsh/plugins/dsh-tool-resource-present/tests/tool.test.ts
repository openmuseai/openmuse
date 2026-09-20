import { readFileSync } from "node:fs";
import { Context } from "@deepseek-ai/cordis";
import ToolRuntime from "@deepseek-ai/dsh-tools";
import SystemPrompt from "@deepseek-ai/dsh-system-prompt";
import type { Agent } from "@deepseek-ai/dsh-agent";
import { ToolCallId, createMessage, createToolResultMessage } from "@deepseek-ai/dsh-llm";
import { Session, SessionId } from "@deepseek-ai/dsh-session";
import { describe, expect, it } from "vitest";
import type { PresentationReceiptV2, PresentationRequestV2 } from "@muse/contract-presentation";
import { OpenResourceService, recordResourceDiscovery } from "@muse/dsh-resource-presentation";
import {
  PRESENT_RESOURCE_TOOL,
  createPresentResourcePlugin,
  presentResourceInputSchema
} from "../src/index.js";

class FakeOpenResource extends OpenResourceService {
  readonly requests: PresentationRequestV2[] = [];
  fail = false;
  constructor(ctx: Context) { super(ctx); }
  request(request: PresentationRequestV2): Promise<PresentationReceiptV2> {
    this.requests.push(request);
    if (this.fail) return Promise.reject(new Error("host offline"));
    return Promise.resolve({
      protocol: "muse.presentation/receipt/v2",
      receiptRef: `prec.${request.requestRef}` as never,
      requestRef: request.requestRef,
      attemptRef: `attempt.${request.requestRef}` as never,
      completedAt: 101,
      traceRef: `trace.${request.requestRef}`,
      result: "opened",
      effectiveMode: "view",
      selectedAdapterRef: "viewer~1.0.0" as never,
      resourceRef: request.resourceRef,
      revision: "revision.1" as never,
      sessionRef: "engine.secret" as never,
      surfaceInstanceRef: "surface.secret" as never,
      warnings: []
    });
  }
  status(): Promise<never> { return Promise.reject(new Error("unused")); }
  cancel(): Promise<never> { return Promise.reject(new Error("unused")); }
}

const fakeAgent = (session: Session): Agent => ({ id: session.id, session } as Agent);

const setup = async () => {
  const ctx = new Context();
  await ctx.plugin(SystemPrompt);
  await ctx.plugin(ToolRuntime);
  const provider = new FakeOpenResource(ctx);
  const fiber = await ctx.plugin(createPresentResourcePlugin({
    clock: () => 100,
    requestRefFactory: () => "preq.agent-1" as never,
    maxAgeMs: 1_000,
    maxEventDistance: 8
  }));
  return { ctx, provider, fiber };
};

describe("present_resource Tool", () => {
  it("exposes no path, engine or credential parameter", () => {
    expect(presentResourceInputSchema).toMatchObject({ required: ["resourceRef"] });
    expect(JSON.stringify(presentResourceInputSchema)).not.toMatch(/path|url|engineId|handle|token|credential/iu);
  });

  it("keeps the model tool unpublished when the rollout flag is disabled", async () => {
    const ctx = new Context();
    await ctx.plugin(SystemPrompt); await ctx.plugin(ToolRuntime);
    new FakeOpenResource(ctx);
    await ctx.plugin(createPresentResourcePlugin({ enabled: false }));
    expect(ctx.tools.schemas()).toEqual([]);
    await ctx.fiber.dispose();
  });

  it("publishes the tool when composed without config, as the Muse bundle does", async () => {
    const ctx = new Context();
    await ctx.plugin(SystemPrompt); await ctx.plugin(ToolRuntime);
    new FakeOpenResource(ctx);
    await ctx.plugin(createPresentResourcePlugin());
    expect(ctx.tools.schemas().map(schema => schema.name)).toEqual([PRESENT_RESOURCE_TOOL]);
    await ctx.fiber.dispose();
  });

  it("presents only a recently discovered ref and keeps the model projection secret-free", async () => {
    const { ctx, provider, fiber } = await setup();
    const session = Session.create(SessionId("session.agent"));
    recordResourceDiscovery(session, { resourceRef: "resource.safe", source: "catalog" });
    const result = await ctx.tools.execute({
      callId: ToolCallId("call.present"), name: PRESENT_RESOURCE_TOOL,
      arguments: { resourceRef: "resource.safe", mode: "view", placement: "side-panel" },
      agent: fakeAgent(session), signal: new AbortController().signal
    });
    expect(result.isError).toBe(false);
    const fixture = JSON.parse(readFileSync(new URL("../fixtures/model-visible.snapshot.json", import.meta.url), "utf8"));
    expect(result.value).toEqual(fixture);
    expect(JSON.stringify(result.value)).not.toMatch(/engine\.secret|surface\.secret|adapter|path|url|handle|token/iu);
    expect(provider.requests[0]?.cause.kind).toBe("agent-tool");
    expect(session.events.map(event => event.type)).toEqual([
      "muse/resource-discovered", "muse/presentation-requested", "muse/presentation-terminal"
    ]);

    session.append("turn/start", { turn: 1 });
    session.append("assistant/message", {
      turn: 1, step: 1,
      message: createMessage({
        role: "assistant",
        content: [{
          type: "tool-call", id: ToolCallId("call.present"), name: PRESENT_RESOURCE_TOOL,
          arguments: JSON.stringify({ resourceRef: "resource.safe", mode: "view", placement: "side-panel" })
        }],
        source: { kind: "model", provider: "mock", model: "mock" }
      })
    }, { surfaceOp: "append" });
    session.append("tool/result", {
      turn: 1, step: 1,
      message: createToolResultMessage({
        callId: ToolCallId("call.present"),
        content: [{ type: "text", text: JSON.stringify(result.value) }], isError: false
      })
    }, { surfaceOp: "append" });
    session.append("turn/end", { turn: 1, reason: { kind: "completed" } });
    const replay = Session.create(SessionId("session.agent.replay"), structuredClone(session.events));
    expect(replay.deriveMessages()).toEqual(session.deriveMessages());
    expect(JSON.stringify(replay.deriveMessages())).toContain("preq.agent-1");
    await fiber.dispose();
    expect(ctx.tools.schemas()).toEqual([]);
    await ctx.fiber.dispose();
  });

  it("rejects an undiscovered ref before calling the Provider", async () => {
    const { ctx, provider } = await setup();
    const session = Session.create(SessionId("session.denied"));
    const result = await ctx.tools.execute({
      callId: ToolCallId("call.denied"), name: PRESENT_RESOURCE_TOOL,
      arguments: { resourceRef: "resource.not-seen" },
      agent: fakeAgent(session), signal: new AbortController().signal
    });
    expect(result).toMatchObject({
      isError: true,
      error: { message: "resourceRef was not recently discovered in this session" }
    });
    expect(provider.requests).toHaveLength(0);
    expect(session.events).toHaveLength(0);
    await ctx.fiber.dispose();
  });

  it("rejects path-shaped input and requires an Agent-owned session", async () => {
    const { ctx } = await setup();
    const pathResult = await ctx.tools.execute({
      callId: ToolCallId("call.path"), name: PRESENT_RESOURCE_TOOL,
      arguments: { resourceRef: "/tmp/private.docx" },
      signal: new AbortController().signal
    });
    expect(pathResult).toMatchObject({ isError: true });
    const noAgent = await ctx.tools.execute({
      callId: ToolCallId("call.no-agent"), name: PRESENT_RESOURCE_TOOL,
      arguments: { resourceRef: "resource.safe" },
      signal: new AbortController().signal
    });
    expect(noAgent).toMatchObject({ isError: true });
    await ctx.fiber.dispose();
  });

  it("records Provider failure as a terminal event and returns a model-visible failure", async () => {
    const { ctx, provider } = await setup(); provider.fail = true;
    const session = Session.create(SessionId("session.failure"));
    recordResourceDiscovery(session, { resourceRef: "resource.safe", source: "search" });
    const result = await ctx.tools.execute({
      callId: ToolCallId("call.failure"), name: PRESENT_RESOURCE_TOOL,
      arguments: { resourceRef: "resource.safe" }, agent: fakeAgent(session),
      signal: new AbortController().signal
    });
    expect(result).toMatchObject({
      isError: false,
      value: { result: "failed", errorCode: "PRESENTATION_PROVIDER_FAILED", retryable: true }
    });
    expect(session.events.at(-1)).toMatchObject({ type: "muse/presentation-terminal" });
    await ctx.fiber.dispose();
  });
});
