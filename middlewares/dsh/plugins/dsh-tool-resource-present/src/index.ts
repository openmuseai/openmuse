import { createHash } from "node:crypto";
import type { Context } from "@deepseek-ai/cordis";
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
  recentResourceEvidence,
  requestPresentation,
  type OpenResourceService,
  type RecentResourcePolicy
} from "@muse/dsh-resource-presentation";
import type {
  JsonSchemaNode,
  ObjectJsonSchema,
  ToolDefinition,
  ToolRuntime
} from "@deepseek-ai/dsh-tools";

declare module "@deepseek-ai/cordis" {
  interface Context { tools: ToolRuntime; openResource: OpenResourceService; }
}

export const PRESENT_RESOURCE_TOOL = "present_resource";

export interface PresentResourceInput {
  readonly resourceRef: string;
  readonly mode?: RequestedMode;
  readonly placement?: PlacementHint;
  readonly anchorHint?: AnchorHintV1;
}

export type PresentResourceOutput = {
  readonly requestRef: string;
  readonly receiptRef: string;
  readonly result: PresentationReceiptV2["result"];
  readonly placement: PlacementHint;
  readonly effectiveMode?: "view" | "ephemeral-edit" | "edit";
  readonly errorCode?: string;
  readonly retryable?: boolean;
};

export interface PresentResourceToolConfig extends Partial<RecentResourcePolicy> {
  readonly enabled?: boolean;
  readonly clock?: () => number;
  readonly requestRefFactory?: () => PresentationRequestRef;
}

export const presentResourceInputSchema: ObjectJsonSchema = {
  type: "object",
  additionalProperties: false,
  required: ["resourceRef"],
  properties: {
    resourceRef: { type: "string", description: "Opaque resourceRef returned by a recent authorized tool." },
    mode: { type: "string", enum: ["view", "prefer-edit", "edit"], default: "view" },
    placement: {
      type: "string", enum: ["current-window", "new-window", "side-panel", "background"], default: "current-window"
    },
    anchorHint: {
      type: "object", additionalProperties: false, required: ["provider", "value"],
      properties: { provider: { type: "string" }, value: {} }
    }
  }
};

export const presentResourceOutputSchema: JsonSchemaNode = {
  type: "object",
  additionalProperties: false,
  required: ["requestRef", "receiptRef", "result", "placement"],
  properties: {
    requestRef: { type: "string" }, receiptRef: { type: "string" },
    result: { type: "string", enum: ["opened", "focused", "fallback", "unsupported", "cancelled", "denied", "failed"] },
    placement: { type: "string", enum: ["current-window", "new-window", "side-panel", "background"] },
    effectiveMode: { type: "string", enum: ["view", "ephemeral-edit", "edit"] },
    errorCode: { type: "string" }, retryable: { type: "boolean" }
  }
};

const opaque = /^[A-Za-z0-9._~-]{1,128}$/u;

const projectedSessionRef = (value: string): string => opaque.test(value)
  ? value
  : `session.${createHash("sha256").update(value).digest("hex").slice(0, 32)}`;

const parseInput = (value: unknown): PresentResourceInput => {
  if (value === null || typeof value !== "object" || Array.isArray(value)) throw new TypeError("arguments must be an object");
  const input = value as Record<string, unknown>;
  if (typeof input.resourceRef !== "string" || !opaque.test(input.resourceRef)) {
    throw new TypeError("resourceRef must be an opaque reference, never a path or URL");
  }
  return value as PresentResourceInput;
};

const projectReceipt = (receipt: PresentationReceiptV2, placement: PlacementHint): PresentResourceOutput =>
  "effectiveMode" in receipt
    ? {
      requestRef: receipt.requestRef,
      receiptRef: receipt.receiptRef,
      result: receipt.result,
      placement,
      effectiveMode: receipt.effectiveMode
    }
    : {
      requestRef: receipt.requestRef,
      receiptRef: receipt.receiptRef,
      result: receipt.result,
      placement,
      errorCode: receipt.errorCode,
      retryable: receipt.retryable
    };

export const createPresentResourceTool = (ctx: Context, config: PresentResourceToolConfig = {}): ToolDefinition => {
  const policy: RecentResourcePolicy = {
    maxAgeMs: config.maxAgeMs ?? 30 * 60_000,
    maxEventDistance: config.maxEventDistance ?? 256
  };
  const clock = config.clock ?? Date.now;
  const requestRefFactory = config.requestRefFactory ?? createPresentationRequestRef;
  return {
    name: PRESENT_RESOURCE_TOOL,
    description: "Present or focus a resource that was recently discovered in this session. Accepts only an opaque resourceRef; engine selection and authorization remain Host-owned.",
    parameters: presentResourceInputSchema as unknown as Record<string, unknown>,
    output: {
      schema: presentResourceOutputSchema,
      render: (_args, value) => [{ type: "text", text: JSON.stringify(value) }],
      presentationMeta: (_args, value) => ({ kind: "muse-resource-presentation", outcome: value })
    },
    execute: async (raw, exec) => {
      const input = parseInput(raw);
      const agent = exec.agent;
      if (agent === undefined) throw new Error("present_resource requires an Agent-owned session");
      if (recentResourceEvidence(agent.session, input.resourceRef, policy, clock()) === undefined) {
        const error = new Error("resourceRef was not recently discovered in this session") as Error & { code: string };
        error.code = "RESOURCE_REF_NOT_RECENT";
        throw error;
      }
      const placement = input.placement ?? "current-window";
      const request: PresentationRequestV2 = {
        protocol: "muse.presentation/request/v2",
        requestRef: requestRefFactory(),
        resourceRef: input.resourceRef as ResourceRef,
        disposition: "open",
        requestedMode: input.mode ?? "view",
        ...(input.anchorHint === undefined ? {} : { anchorHint: input.anchorHint }),
        placementHint: placement,
        cause: { kind: "agent-tool", sessionRef: projectedSessionRef(String(agent.session.id)) },
        requestedAt: clock()
      };
      const receipt = await requestPresentation(ctx.openResource, agent.session, request, {
        channel: "agent",
        sessionId: String(agent.session.id),
        toolCallId: String(exec.callId),
        signal: exec.signal
      });
      return projectReceipt(receipt, placement);
    }
  };
};

export const createPresentResourcePlugin = (config: PresentResourceToolConfig = {}) => ({
  name: "muse-tool-resource-present",
  inject: ["openResource", "tools"] as const,
  apply(ctx: Context): void {
    if (config.enabled === false) return;
    ctx.effect(() => ctx.tools.register(createPresentResourceTool(ctx, config)), "muse.presentResourceTool");
  }
});

const plugin = createPresentResourcePlugin();
export const name = plugin.name;
export const inject = plugin.inject;
export const apply = plugin.apply;
