import type { EngineSessionState } from "./types.js";

const transitions: Readonly<Record<EngineSessionState, readonly EngineSessionState[]>> = {
  allocating: ["materializing", "failed", "closing"],
  materializing: ["starting", "failed", "closing"],
  starting: ["ready", "failed", "closing"],
  ready: ["focused", "background", "dirty", "closing"],
  focused: ["ready", "background", "dirty", "closing"],
  background: ["ready", "focused", "dirty", "closing"],
  dirty: ["committing", "closing"],
  committing: ["ready", "dirty", "conflict", "failed", "closing"],
  conflict: ["dirty", "committing", "closing"],
  failed: ["closing", "closed"],
  closing: ["closed", "forced-terminated"],
  closed: [],
  "forced-terminated": []
};

const writableOnly = new Set<EngineSessionState>(["dirty", "committing", "conflict"]);

export class InvalidEngineSessionTransitionError extends Error {
  readonly code = "INVALID_ENGINE_SESSION_TRANSITION";
  constructor(readonly from: EngineSessionState, readonly to: EngineSessionState, readonly reason: "edge" | "read-only") {
    super(`INVALID_ENGINE_SESSION_TRANSITION: ${from} -> ${to} (${reason})`);
  }
}

export const assertEngineSessionTransition = (
  from: EngineSessionState,
  to: EngineSessionState,
  options: { readonly writable: boolean }
): void => {
  if (!transitions[from].includes(to)) throw new InvalidEngineSessionTransitionError(from, to, "edge");
  if (!options.writable && writableOnly.has(to)) throw new InvalidEngineSessionTransitionError(from, to, "read-only");
};

export const isTerminalEngineSessionState = (state: EngineSessionState): boolean =>
  state === "closed" || state === "forced-terminated";
