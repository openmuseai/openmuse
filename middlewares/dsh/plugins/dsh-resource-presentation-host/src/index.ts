import { createHash, randomUUID } from "node:crypto";
import type { Context } from "@deepseek-ai/cordis";
import {
  validatePresentationValue,
  type PresentationReceiptV2,
  type PresentationRequestRef,
  type PresentationRequestV2
} from "@muse/contract-presentation";
import {
  OpenResourceService,
  RESOURCE_PRESENTATION_FAMILY,
  RESOURCE_PRESENTATION_OPERATIONS,
  presentationOperationSchemaDigest,
  type PresentationCancelResult,
  type PresentationInvocationSource,
  type PresentationStatus
} from "@muse/dsh-resource-presentation";
import {
  digestInput,
  isOpaqueId,
  type BindRequestPayload,
  type BridgeEventPayload,
  type BridgeResult,
  type CapabilityDescriptor,
  type DiscoverResponseValue,
  type EventCursor,
  type InvokeRequestPayload,
  type JsonValue,
  type WireBinding,
  type WireEnvelope
} from "@muse/host-bridge";
import type { DshInvocationSource, MuseHostServiceApi } from "@muse/host-bridge/dsh";

declare module "@deepseek-ai/cordis" {
  interface Context { museHost: MuseHostServiceApi; }
  interface Events { "museHost/event"(event: BridgeEventPayload): void; }
}

export interface HostPresentationProviderConfig {
  readonly discoveryTimeoutMs?: number;
  readonly invocationTimeoutMs?: number;
  readonly bindingRefreshSkewMs?: number;
  readonly maxTerminalReceipts?: number;
}

interface BoundCapability {
  readonly binding: WireBinding;
  readonly hostGeneration: string;
}

interface TerminalEntry {
  readonly requestDigest?: string;
  readonly receipt: PresentationReceiptV2;
}

interface InflightRequest {
  readonly requestDigest: string;
  readonly promise: Promise<PresentationReceiptV2>;
}

export class PresentationProviderError extends Error {
  constructor(readonly code: string, message: string) { super(message); }
}

const positive = (value: number | undefined, fallback: number, field: string): number => {
  const resolved = value ?? fallback;
  if (!Number.isSafeInteger(resolved) || resolved <= 0) throw new TypeError(`${field} must be positive`);
  return resolved;
};

const unwrap = <T>(envelope: WireEnvelope, expected: string): T => {
  if (envelope.kind !== expected) throw new PresentationProviderError("UNEXPECTED_RESPONSE", `expected ${expected}`);
  const result = envelope.payload as unknown as BridgeResult<T>;
  if (result === null || typeof result !== "object" || typeof result.ok !== "boolean") {
    throw new PresentationProviderError("INVALID_RESPONSE", `${expected} is not a BridgeResult`);
  }
  if (!result.ok) throw new PresentationProviderError(result.error.code, result.error.message);
  return result.value;
};

const projectScopeRef = (namespace: string, value: string): string => isOpaqueId(value)
  ? value
  : `${namespace}.${createHash("sha256").update(namespace).update("\0").update(value).digest("hex").slice(0, 32)}`;

const scopeHint = (source: PresentationInvocationSource) => ({
  refs: {
    "muse.session": projectScopeRef("session", source.sessionId),
    ...(source.actorScopeRef === undefined ? {} : { "muse.actor": projectScopeRef("actor", source.actorScopeRef) }),
    ...(source.workspaceScopeRef === undefined
      ? {}
      : { "muse.workspace": projectScopeRef("workspace", source.workspaceScopeRef) })
  }
});

const sourceOf = (source: PresentationInvocationSource): DshInvocationSource => ({
  sessionId: source.sessionId,
  ...(source.turn === undefined ? {} : { turn: source.turn }),
  ...(source.step === undefined ? {} : { step: source.step }),
  ...(source.toolCallId === undefined ? {} : { toolCallId: source.toolCallId }),
  signal: source.signal
});

const keyOf = (source: PresentationInvocationSource): string =>
  [source.sessionId, source.actorScopeRef ?? "", source.workspaceScopeRef ?? ""].join("\u0000");

const descriptorCompatible = (descriptor: CapabilityDescriptor): boolean => {
  if (descriptor.familyId !== RESOURCE_PRESENTATION_FAMILY || descriptor.contractVersion.major !== 2) return false;
  const operations = new Map(descriptor.operations.map(operation => [operation.operationId, operation]));
  for (const name of ["request", "status", "cancel"] as const) {
    const operation = operations.get(RESOURCE_PRESENTATION_OPERATIONS[name]);
    if (operation === undefined) return false;
    if (String(operation.inputSchema.sha256) !== presentationOperationSchemaDigest(name, "input")) return false;
    if (String(operation.outputSchema.sha256) !== presentationOperationSchemaDigest(name, "output")) return false;
    if (operation.cancellable !== true) return false;
    if (name === "status" && operation.effect !== "read") return false;
    if (name !== "status" && operation.effect !== "local_write") return false;
    if (name === "request" && operation.idempotency !== "required") return false;
  }
  return true;
};

export class HostOpenResourceService extends OpenResourceService {
  private readonly discoveryTimeoutMs: number;
  private readonly invocationTimeoutMs: number;
  private readonly refreshSkewMs: number;
  private readonly maxTerminalReceipts: number;
  private readonly lifecycle = new AbortController();
  private readonly bindings = new Map<string, BoundCapability>();
  private readonly terminal = new Map<string, TerminalEntry>();
  private readonly inflightRequests = new Map<string, InflightRequest>();
  private readonly active = new Set<Promise<unknown>>();
  private disposed = false;

  constructor(ctx: Context, config: HostPresentationProviderConfig = {}) {
    super(ctx);
    this.discoveryTimeoutMs = positive(config.discoveryTimeoutMs, 15_000, "discoveryTimeoutMs");
    this.invocationTimeoutMs = positive(config.invocationTimeoutMs, 60_000, "invocationTimeoutMs");
    this.refreshSkewMs = positive(config.bindingRefreshSkewMs, 1_000, "bindingRefreshSkewMs");
    this.maxTerminalReceipts = positive(config.maxTerminalReceipts, 1_024, "maxTerminalReceipts");
    ctx.on("museHost/event", event => this.onHostEvent(event));
  }

  request(requestValue: PresentationRequestV2, source: PresentationInvocationSource): Promise<PresentationReceiptV2> {
    return this.track(() => this.requestOnce(requestValue, source));
  }

  private async requestOnce(
    requestValue: PresentationRequestV2,
    source: PresentationInvocationSource
  ): Promise<PresentationReceiptV2> {
      const request = validatePresentationValue<PresentationRequestV2>("request", requestValue);
      const requestDigest = String(digestInput(request as unknown as JsonValue));
      const cached = this.terminal.get(request.requestRef);
      if (cached !== undefined) {
        if (cached.requestDigest !== undefined && cached.requestDigest !== requestDigest) {
          throw new PresentationProviderError("IDEMPOTENCY_CONFLICT", "requestRef was reused with different input");
        }
        return structuredClone(cached.receipt);
      }
      const inflight = this.inflightRequests.get(request.requestRef);
      if (inflight !== undefined) {
        if (inflight.requestDigest !== requestDigest) {
          throw new PresentationProviderError("IDEMPOTENCY_CONFLICT", "requestRef was reused with different input");
        }
        return inflight.promise;
      }
      const operation = (async () => {
        const value = await this.invoke("request", request as unknown as JsonValue, source, String(request.requestRef));
        const receipt = validatePresentationValue<PresentationReceiptV2>("receipt", value);
        if (receipt.requestRef !== request.requestRef) {
          throw new PresentationProviderError("REQUEST_REF_MISMATCH", "Host receipt does not match requestRef");
        }
        this.cacheReceipt(request.requestRef, requestDigest, receipt);
        return receipt;
      })();
      this.inflightRequests.set(request.requestRef, { requestDigest, promise: operation });
      try {
        return await operation;
      } finally {
        if (this.inflightRequests.get(request.requestRef)?.promise === operation) {
          this.inflightRequests.delete(request.requestRef);
        }
      }
  }

  status(requestRef: PresentationRequestRef, source: PresentationInvocationSource): Promise<PresentationStatus> {
    return this.track(async () => {
      const cached = this.terminal.get(requestRef);
      if (cached !== undefined) {
        return {
          requestRef, state: "terminal", updatedAt: cached.receipt.completedAt,
          receipt: structuredClone(cached.receipt)
        };
      }
      const value = await this.invoke("status", { requestRef } as unknown as JsonValue, source);
      return this.statusValue(requestRef, value);
    });
  }

  cancel(requestRef: PresentationRequestRef, source: PresentationInvocationSource): Promise<PresentationCancelResult> {
    return this.track(async () => {
      const cached = this.terminal.get(requestRef);
      if (cached !== undefined) {
        return {
          requestRef, disposition: "already_terminal", updatedAt: Date.now(), receipt: structuredClone(cached.receipt)
        };
      }
      const value = await this.invoke("cancel", { requestRef } as unknown as JsonValue, source);
      if (value === null || typeof value !== "object" || Array.isArray(value)) {
        throw new PresentationProviderError("INVALID_CANCEL", "Host returned an invalid cancel response");
      }
      const raw = value as Record<string, unknown>;
      if (raw.requestRef !== requestRef || !["accepted", "already_terminal", "not_found"].includes(String(raw.disposition))
        || !Number.isSafeInteger(raw.updatedAt)) {
        throw new PresentationProviderError("INVALID_CANCEL", "Host returned an invalid cancel response");
      }
      const result: PresentationCancelResult = {
        requestRef,
        disposition: raw.disposition as PresentationCancelResult["disposition"],
        updatedAt: raw.updatedAt as number,
        ...(raw.receipt === undefined ? {} : {
          receipt: validatePresentationValue<PresentationReceiptV2>("receipt", raw.receipt)
        })
      };
      if (result.receipt !== undefined) this.cacheReceipt(requestRef, undefined, result.receipt);
      return result;
    });
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    this.lifecycle.abort(new Error("presentation Provider disposed"));
    this.bindings.clear();
    await Promise.allSettled([...this.active]);
  }

  snapshot(): { readonly bindings: number; readonly terminalReceipts: number; readonly active: number } {
    return { bindings: this.bindings.size, terminalReceipts: this.terminal.size, active: this.active.size };
  }

  private async invoke(
    operation: keyof typeof RESOURCE_PRESENTATION_OPERATIONS,
    input: JsonValue,
    source: PresentationInvocationSource,
    idempotencyKey?: string
  ): Promise<JsonValue> {
    this.assertOpen();
    const signal = AbortSignal.any([source.signal, this.lifecycle.signal]);
    const capability = await this.binding(source, signal);
    const deadlineAt = Date.now() + this.invocationTimeoutMs;
    const payload: InvokeRequestPayload = {
      traceId: `trace.${randomUUID()}` as never,
      bindingId: capability.binding.bindingId,
      operationId: RESOURCE_PRESENTATION_OPERATIONS[operation],
      input,
      deadlineAt,
      cancellationId: operation === "request" ? String((input as { requestRef: string }).requestRef) : randomUUID(),
      ...(idempotencyKey === undefined ? {} : { idempotencyKey })
    };
    const response = await this.ctx.museHost.invoke(payload, sourceOf({ ...source, signal }));
    if (!response.ok) throw new PresentationProviderError(response.error.code, response.error.message);
    return response.value;
  }

  private async binding(source: PresentationInvocationSource, signal: AbortSignal): Promise<BoundCapability> {
    const key = keyOf(source);
    const ready = await this.ctx.museHost.connect(signal);
    const cached = this.bindings.get(key);
    if (cached !== undefined && cached.hostGeneration === ready.hello.hostGeneration
      && cached.binding.expiresAt - this.refreshSkewMs > Date.now()) return cached;

    const descriptors = await this.discover(source, signal, ready.hello.limits.maxDiscoverDescriptors);
    const descriptor = descriptors
      .filter(descriptorCompatible)
      .sort((left, right) => String(left.descriptorId).localeCompare(String(right.descriptorId)))[0];
    if (descriptor === undefined) {
      throw new PresentationProviderError("CAPABILITY_UNAVAILABLE", "No compatible resource presentation capability");
    }
    const deadlineAt = Date.now() + this.discoveryTimeoutMs;
    const bindRequest: BindRequestPayload = {
      descriptorId: descriptor.descriptorId,
      descriptorRevision: descriptor.revision,
      operationIds: Object.values(RESOURCE_PRESENTATION_OPERATIONS),
      scopeHint: scopeHint(source),
      deadlineAt
    };
    const binding = unwrap<WireBinding>(await this.ctx.museHost.request(
      "bind.request", bindRequest as unknown as JsonValue, { signal, deadlineAt }
    ), "bind.response");
    if (binding.descriptorId !== descriptor.descriptorId || binding.descriptorRevision !== descriptor.revision
      || binding.hostGeneration !== ready.hello.hostGeneration || binding.expiresAt <= Date.now()) {
      throw new PresentationProviderError("INVALID_BINDING", "Host returned a stale or mismatched binding");
    }
    const operationIds = new Set(binding.operations.map(operation => operation.operationId));
    if (Object.values(RESOURCE_PRESENTATION_OPERATIONS).some(operation => !operationIds.has(operation))) {
      throw new PresentationProviderError("INVALID_BINDING", "Host binding omitted a required operation");
    }
    const result = { binding, hostGeneration: String(ready.hello.hostGeneration) };
    this.bindings.set(key, result);
    return result;
  }

  private async discover(
    source: PresentationInvocationSource,
    signal: AbortSignal,
    maxDescriptors: number
  ): Promise<CapabilityDescriptor[]> {
    const descriptors: CapabilityDescriptor[] = [];
    const cursors = new Set<string>();
    let cursor: EventCursor | undefined;
    do {
      const deadlineAt = Date.now() + this.discoveryTimeoutMs;
      const discovered = unwrap<DiscoverResponseValue>(await this.ctx.museHost.request("discover.request", {
        deadlineAt,
        pageSize: maxDescriptors,
        families: [RESOURCE_PRESENTATION_FAMILY],
        scopeHint: scopeHint(source),
        ...(cursor === undefined ? {} : { cursor })
      } as unknown as JsonValue, { signal, deadlineAt }), "discover.response");
      descriptors.push(...discovered.descriptors);
      if (descriptors.length > maxDescriptors) {
        throw new PresentationProviderError("DISCOVERY_LIMIT", "Host exceeded the descriptor discovery limit");
      }
      cursor = discovered.nextCursor;
      if (cursor !== undefined && cursors.has(cursor)) {
        throw new PresentationProviderError("DISCOVERY_CURSOR_LOOP", "Host repeated a discovery cursor");
      }
      if (cursor !== undefined) cursors.add(cursor);
    } while (cursor !== undefined);
    return descriptors;
  }

  private statusValue(requestRef: PresentationRequestRef, value: JsonValue): PresentationStatus {
    if (value === null || typeof value !== "object" || Array.isArray(value)) {
      throw new PresentationProviderError("INVALID_STATUS", "Host returned an invalid status response");
    }
    const raw = value as Record<string, unknown>;
    if (raw.requestRef !== requestRef || !["pending", "terminal", "unknown"].includes(String(raw.state))
      || !Number.isSafeInteger(raw.updatedAt)) {
      throw new PresentationProviderError("INVALID_STATUS", "Host returned an invalid status response");
    }
    if (raw.state === "terminal") {
      const receipt = validatePresentationValue<PresentationReceiptV2>("receipt", raw.receipt);
      if (receipt.requestRef !== requestRef) throw new PresentationProviderError("REQUEST_REF_MISMATCH", "status receipt mismatch");
      this.cacheReceipt(requestRef, undefined, receipt);
      return { requestRef, state: "terminal", updatedAt: raw.updatedAt as number, receipt };
    }
    if (raw.receipt !== undefined) throw new PresentationProviderError("INVALID_STATUS", "non-terminal status has receipt");
    return { requestRef, state: raw.state as "pending" | "unknown", updatedAt: raw.updatedAt as number };
  }

  private onHostEvent(event: BridgeEventPayload): void {
    const kind = event.data.eventKind;
    if (kind === "host.generation.changed" || kind === "descriptor.changed") this.bindings.clear();
    if (kind === "binding.invalidated") {
      for (const [key, value] of this.bindings) {
        if (value.binding.bindingId === event.data.bindingId) this.bindings.delete(key);
      }
    }
  }

  private cacheReceipt(requestRef: string, requestDigest: string | undefined, receipt: PresentationReceiptV2): void {
    this.terminal.delete(requestRef);
    this.terminal.set(requestRef, {
      ...(requestDigest === undefined ? {} : { requestDigest }),
      receipt: structuredClone(receipt)
    });
    while (this.terminal.size > this.maxTerminalReceipts) {
      const oldest = this.terminal.keys().next().value as string | undefined;
      if (oldest === undefined) break;
      this.terminal.delete(oldest);
    }
  }

  private track<T>(operation: () => Promise<T>): Promise<T> {
    const promise = operation();
    this.active.add(promise);
    void promise.finally(() => this.active.delete(promise)).catch(() => undefined);
    return promise;
  }

  private assertOpen(): void {
    if (this.disposed) throw new PresentationProviderError("PROVIDER_DISPOSED", "presentation Provider is disposed");
  }
}

export const createHostResourcePresentationPlugin = (config: HostPresentationProviderConfig = {}) => ({
  name: "muse-resource-presentation-host",
  inject: ["museHost"] as const,
  apply(ctx: Context): void {
    const service = new HostOpenResourceService(ctx, config);
    ctx.effect(() => () => service.dispose(), "muse.resourcePresentationHost.dispose");
  }
});

const plugin = createHostResourcePresentationPlugin();
export const name = plugin.name;
export const inject = plugin.inject;
export const apply = plugin.apply;
