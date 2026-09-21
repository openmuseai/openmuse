/**
 * Host-owned reference minting for chain 1 (DSH panel -> Host open).
 *
 * A `resourceRef` is opaque and its interpretation belongs to the Host, so DSH
 * must not invent one from a device path. What DSH can send is a locator in the
 * Host's own coordinate system — the Mount scope plus the mount-relative POSIX
 * path resolved inside that Mount — and the Host answers with the opaque ref it
 * minted for that resource. The locator is therefore the only step that turns
 * "the file the user clicked" into something the presentation seam accepts, and
 * it is the step that keeps device paths off the wire.
 *
 * The capability family is `muse.resource-locator` major 1 with the single
 * `resource.locator.resolve` read operation, mirroring how
 * `@muse/dsh-resource-presentation-host` binds `muse.resource-presentation`
 * major 2. A Host that does not advertise it produces a readable failure
 * (`HOST_LOCATOR_UNAVAILABLE`) instead of a silent path-shaped fallback.
 */
import { createHash, randomUUID } from "node:crypto";
import type { Context } from "@deepseek-ai/cordis";
import {
  digestSchema,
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
import { isOpaqueResourceRef, MAX_OPAQUE_REF_LENGTH } from "@muse/plugin-appflowy-workspace";

/** Host capability family that mints opaque refs for binding-scoped targets. */
export const RESOURCE_LOCATOR_FAMILY = "muse.resource-locator";

/** Contract major of the locator family this client binds. */
export const RESOURCE_LOCATOR_MAJOR = 1;

/** Operation that resolves one Mount-relative locator into an opaque ref. */
export const RESOURCE_LOCATOR_OPERATION = "resource.locator.resolve";

/** Operations this client requires of a locator capability. */
export const RESOURCE_LOCATOR_OPERATIONS = [RESOURCE_LOCATOR_OPERATION] as const;

/** Longest accepted Mount scope reference. */
export const MAX_MOUNT_REF_LENGTH = 256;

/** Longest accepted mount-relative path, matching the legacy path bound. */
export const MAX_RELATIVE_PATH_LENGTH = 4096;

const DISCOVERY_TIMEOUT_MS = 15_000;
const INVOCATION_TIMEOUT_MS = 30_000;
const BINDING_REFRESH_SKEW_MS = 1_000;

/**
 * Failure of the locator seam. `reasonCode` is the value the panel and the file
 * dialog show, and the value the acceptance test reads, so it is always an
 * upper-case code: either the Host's own bridge error code or one of this
 * module's `HOST_LOCATOR_*` codes.
 */
export class ResourceLocateError extends Error {
  /** Detail without the reason-code prefix. */
  readonly detail: string;
  constructor(readonly reasonCode: string, detail: string) {
    super(`${reasonCode}: ${detail}`);
    this.name = "ResourceLocateError";
    this.detail = detail;
  }
}

/** Input schema digest the Host compares against its own declaration. */
export const resourceLocatorInputSchemaDigest = (): string => digestSchema({
  $schema: "https://json-schema.org/draft/2020-12/schema",
  type: "object",
  additionalProperties: false,
  required: ["mountRef", "relativePath"],
  properties: {
    mountRef: { type: "string", minLength: 1, maxLength: MAX_MOUNT_REF_LENGTH },
    relativePath: { type: "string", maxLength: MAX_RELATIVE_PATH_LENGTH },
    disposition: { enum: ["view", "edit"] }
  }
} as unknown as JsonValue);

/** One binding-scoped locator. Never a device path. */
export interface ResourceLocator {
  readonly mountRef: string;
  /** Mount-relative POSIX path, empty for the Mount root itself. */
  readonly relativePath: string;
  readonly disposition?: "view" | "edit";
}

/** The opaque ref the Host minted for one locator. */
export interface LocatedResource {
  readonly resourceRef: string;
  readonly displayName?: string;
}

/** Invocation scope of one locate call. */
export interface LocateSource {
  /**
   * Session scope hint; the panel opener may not know one. The Host bridge
   * refuses to mint a ref without a session or an agent, so a caller that
   * knows one must pass it: the identity is what scopes the minted ref.
   */
  readonly sessionId?: string;
  /** Agent scope hint, used when no single session is addressable. */
  readonly agentId?: string;
  /** Turn and step boundaries of the invocation that asked; optional. */
  readonly turn?: number;
  readonly step?: number;
  /** Tool call that asked, when the request came from a tool. */
  readonly toolCallId?: string;
  readonly workspaceScopeRef?: string;
  readonly signal: AbortSignal;
}

/** The seam the panel ingress and the host opener consume. */
export interface HostResourceLocator {
  locate(locator: ResourceLocator, source: LocateSource): Promise<LocatedResource>;
}

/**
 * Whether a locator names a target without carrying a device path.
 * @param locator - locator to check.
 * @returns true when the Mount scope and the relative path are both well formed.
 */
export const isLocatableResource = (locator: ResourceLocator): boolean => {
  if (locator.mountRef.length === 0 || locator.mountRef.length > MAX_MOUNT_REF_LENGTH) return false;
  if (/[\u0000-\u001f]/u.test(locator.mountRef)) return false;
  const path = locator.relativePath;
  if (path.length > MAX_RELATIVE_PATH_LENGTH) return false;
  if (path.includes("\u0000")) return false;
  if (path.startsWith("/") || path.startsWith("\\")) return false;
  if (/^[A-Za-z]:/u.test(path)) return false;
  return !path.split("/").includes("..");
};

const scopeRef = (namespace: string, value: string): string => /^[A-Za-z0-9._~-]{1,128}$/u.test(value)
  ? value
  : `${namespace}.${createHash("sha256").update(namespace).update("\u0000").update(value).digest("hex").slice(0, 32)}`;

const scopeHint = (source: LocateSource) => ({
  refs: {
    ...(source.sessionId === undefined ? {} : { "muse.session": scopeRef("session", source.sessionId) }),
    ...(source.workspaceScopeRef === undefined
      ? {}
      : { "muse.workspace": scopeRef("workspace", source.workspaceScopeRef) })
  }
});

const invocationSource = (source: LocateSource): DshInvocationSource => ({
  ...(source.sessionId === undefined ? {} : { sessionId: source.sessionId }),
  ...(source.agentId === undefined ? {} : { agent: { id: source.agentId } }),
  ...(source.turn === undefined ? {} : { turn: source.turn }),
  ...(source.step === undefined ? {} : { step: source.step }),
  ...(source.toolCallId === undefined ? {} : { toolCallId: source.toolCallId }),
  signal: source.signal
});

const unwrap = <T>(envelope: WireEnvelope, expected: string): T => {
  if (envelope.kind !== expected) {
    throw new ResourceLocateError("HOST_LOCATOR_INVALID", `Host answered ${envelope.kind} instead of ${expected}`);
  }
  const result = envelope.payload as unknown as BridgeResult<T>;
  if (result === null || typeof result !== "object" || typeof result.ok !== "boolean") {
    throw new ResourceLocateError("HOST_LOCATOR_INVALID", `${expected} is not a bridge result`);
  }
  if (!result.ok) throw new ResourceLocateError(result.error.code, result.error.message);
  return result.value;
};

interface BoundLocator {
  readonly binding: WireBinding;
  readonly hostGeneration: string;
}

const locatorCompatible = (descriptor: CapabilityDescriptor): boolean => {
  if (descriptor.familyId !== RESOURCE_LOCATOR_FAMILY || descriptor.contractVersion.major !== RESOURCE_LOCATOR_MAJOR) {
    return false;
  }
  const operation = descriptor.operations.find(candidate => candidate.operationId === RESOURCE_LOCATOR_OPERATION);
  return operation !== undefined && operation.effect === "read" && operation.cancellable === true;
};

/**
 * Create the locator client over the Muse Host bridge.
 * @param ctx - context owning the `museHost` service.
 * @returns a locator that discovers, binds and invokes `muse.resource-locator@1`.
 */
export const createHostResourceLocator = (ctx: Context): HostResourceLocator => {
  const bindings = new Map<string, BoundLocator>();
  // The service is read per call: the panel route registers before a profile
  // necessarily composes the Host bridge, and a click must then fail with a
  // readable code rather than with a property-access error.
  const hostOf = (): MuseHostServiceApi => {
    const service = ctx.get("museHost") as MuseHostServiceApi | undefined;
    if (service === undefined) {
      throw new ResourceLocateError("HOST_UNAVAILABLE", "the Muse Host bridge is not composed");
    }
    return service;
  };

  ctx.on("museHost/event", event => {
    const kind = event.data.eventKind;
    if (kind === "host.generation.changed" || kind === "descriptor.changed") bindings.clear();
  });

  const binding = async (source: LocateSource, signal: AbortSignal): Promise<BoundLocator> => {
    const host = hostOf();
    const key = [source.sessionId ?? "", source.workspaceScopeRef ?? ""].join("\u0000");
    const ready = await host.connect(signal);
    const cached = bindings.get(key);
    if (
      cached !== undefined
      && cached.hostGeneration === ready.hello.hostGeneration
      && cached.binding.expiresAt - BINDING_REFRESH_SKEW_MS > Date.now()
    ) return cached;

    const descriptors: CapabilityDescriptor[] = [];
    const cursors = new Set<string>();
    let cursor: EventCursor | undefined;
    const limit = ready.hello.limits.maxDiscoverDescriptors;
    do {
      const deadlineAt = Date.now() + DISCOVERY_TIMEOUT_MS;
      const discovered = unwrap<DiscoverResponseValue>(await host.request("discover.request", {
        deadlineAt,
        pageSize: limit,
        families: [RESOURCE_LOCATOR_FAMILY],
        scopeHint: scopeHint(source),
        ...(cursor === undefined ? {} : { cursor })
      } as unknown as JsonValue, { signal, deadlineAt }), "discover.response");
      descriptors.push(...discovered.descriptors);
      if (descriptors.length > limit) {
        throw new ResourceLocateError("HOST_LOCATOR_INVALID", "Host exceeded the descriptor discovery limit");
      }
      cursor = discovered.nextCursor;
      if (cursor !== undefined && cursors.has(cursor)) {
        throw new ResourceLocateError("HOST_LOCATOR_INVALID", "Host repeated a discovery cursor");
      }
      if (cursor !== undefined) cursors.add(cursor);
    } while (cursor !== undefined);

    const descriptor = descriptors
      .filter(locatorCompatible)
      .sort((left, right) => String(left.descriptorId).localeCompare(String(right.descriptorId)))[0];
    if (descriptor === undefined) {
      throw new ResourceLocateError(
        "HOST_LOCATOR_UNAVAILABLE",
        `the Host advertises no ${RESOURCE_LOCATOR_FAMILY}@${RESOURCE_LOCATOR_MAJOR} provider, so an opaque resourceRef cannot be minted`
      );
    }
    const deadlineAt = Date.now() + DISCOVERY_TIMEOUT_MS;
    const request: BindRequestPayload = {
      descriptorId: descriptor.descriptorId,
      descriptorRevision: descriptor.revision,
      operationIds: [...RESOURCE_LOCATOR_OPERATIONS],
      scopeHint: scopeHint(source),
      deadlineAt
    };
    const bound = unwrap<WireBinding>(
      await host.request("bind.request", request as unknown as JsonValue, { signal, deadlineAt }),
      "bind.response"
    );
    if (
      bound.descriptorId !== descriptor.descriptorId
      || bound.descriptorRevision !== descriptor.revision
      || bound.hostGeneration !== ready.hello.hostGeneration
      || bound.expiresAt <= Date.now()
      || !bound.operations.some(operation => operation.operationId === RESOURCE_LOCATOR_OPERATION)
    ) {
      throw new ResourceLocateError("HOST_LOCATOR_INVALID", "Host returned a stale or incomplete locator binding");
    }
    const value = { binding: bound, hostGeneration: String(ready.hello.hostGeneration) };
    bindings.set(key, value);
    return value;
  };

  return {
    async locate(locator: ResourceLocator, source: LocateSource): Promise<LocatedResource> {
      if (!isLocatableResource(locator)) {
        throw new ResourceLocateError(
          "RESOURCE_LOCATOR_INVALID",
          "a locator must name a Mount scope and a mount-relative path, never a device path"
        );
      }
      const signal = source.signal;
      const capability = await binding(source, signal);
      const deadlineAt = Date.now() + INVOCATION_TIMEOUT_MS;      const payload: InvokeRequestPayload = {
        traceId: `trace.${randomUUID()}` as never,
        bindingId: capability.binding.bindingId,
        operationId: RESOURCE_LOCATOR_OPERATION,
        input: {
          mountRef: locator.mountRef,
          relativePath: locator.relativePath,
          ...(locator.disposition === undefined ? {} : { disposition: locator.disposition })
        } as unknown as JsonValue,
        deadlineAt,
        cancellationId: randomUUID()
      };
      const answer = await hostOf().invoke(payload, invocationSource(source));
      if (!answer.ok) throw new ResourceLocateError(answer.error.code, answer.error.message);
      const value = answer.value;
      if (value === null || typeof value !== "object" || Array.isArray(value)) {
        throw new ResourceLocateError("HOST_LOCATOR_INVALID", "Host returned an invalid locator answer");
      }
      const raw = value as Record<string, unknown>;
      if (!isOpaqueResourceRef(raw.resourceRef)) {
        throw new ResourceLocateError(
          "HOST_LOCATOR_INVALID",
          `Host must answer with an opaque resourceRef of at most ${MAX_OPAQUE_REF_LENGTH} characters`
        );
      }
      return {
        resourceRef: raw.resourceRef,
        ...(typeof raw.displayName === "string" ? { displayName: raw.displayName } : {})
      };
    }
  };
};
