/**
 * In-process event bus for binding changes. The panel reads it through the
 * `GET /muse/v1/workspace/binding/events` SSE stream so the UI can follow the
 * Host without polling, while the receipt stays the durable record.
 */
import type { JsonValue } from "@muse/host-bridge";

/** Event names the binding surface publishes. */
export const WORKSPACE_BINDING_EVENT_NAMES = [
  "binding.applied",
  "binding.rejected",
  "mount.unavailable",
  "mount.activated"
] as const;

/** One published binding event name. */
export type WorkspaceBindingEventName = (typeof WORKSPACE_BINDING_EVENT_NAMES)[number];

/** One binding event delivered to subscribers. */
export interface WorkspaceBindingEvent {
  readonly event: WorkspaceBindingEventName;
  readonly at: number;
  readonly detail: JsonValue;
}

type Listener = (event: WorkspaceBindingEvent) => void;

const listeners = new Set<Listener>();

/** Upper bound of concurrent SSE subscribers; protects a long-lived sidecar. */
export const MAX_BINDING_EVENT_LISTENERS = 32;

/** Current number of subscribers (diagnostics and tests). */
export const workspaceBindingEventListeners = (): number => listeners.size;

/**
 * Subscribe to binding events.
 * @param listener - called for every event published after subscription.
 * @returns an unsubscribe function.
 */
export const subscribeWorkspaceBindingEvents = (listener: Listener): (() => void) => {
  if (listeners.size >= MAX_BINDING_EVENT_LISTENERS) {
    throw new Error("TOO_MANY_BINDING_EVENT_LISTENERS");
  }
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};

/** Test helper: drop every subscriber. */
export const resetWorkspaceBindingEvents = (): void => {
  listeners.clear();
};

/**
 * Publish one binding event. A throwing subscriber is isolated so the binding
 * apply path can never be broken by the panel surface.
 * @param event - event name.
 * @param detail - JSON detail (never contains a device path).
 */
export const publishWorkspaceBindingEvent = (
  event: WorkspaceBindingEventName,
  detail: JsonValue
): void => {
  const payload: WorkspaceBindingEvent = { event, at: Date.now(), detail };
  for (const listener of [...listeners]) {
    try {
      listener(payload);
    } catch {
      // A broken subscriber must not break binding application.
    }
  }
};

/**
 * Encode one server-sent event frame.
 * @param event - SSE event name (`snapshot`, a binding event, or `ping`).
 * @param data - JSON payload; omitted for comment-style heartbeats.
 * @param id - optional SSE id, used for replay gaps.
 */
export const encodeWorkspaceBindingSseFrame = (
  event: string,
  data?: JsonValue,
  id?: number
): string => {
  const lines: string[] = [];
  if (id !== undefined) lines.push(`id: ${id}`);
  lines.push(`event: ${event}`);
  if (data !== undefined) lines.push(`data: ${JSON.stringify(data)}`);
  return `${lines.join("\n")}\n\n`;
};
