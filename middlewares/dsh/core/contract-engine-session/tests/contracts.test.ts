import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";
import { InvalidEngineSessionTransitionError, assertEngineSessionTransition, engineSessionSchemaDigest, isTerminalEngineSessionState, validateEngineSessionValue, type EngineSessionSchemaKind } from "../src/index.js";

interface Fixture { readonly name: string; readonly kind: EngineSessionSchemaKind; readonly valid: boolean; readonly value: unknown }
const fixtures = JSON.parse(await readFile(new URL("../fixtures/v1/messages.json", import.meta.url), "utf8")) as Fixture[];
const expectedDigests = JSON.parse(await readFile(new URL("../fixtures/v1/schema-digests.json", import.meta.url), "utf8")) as Record<string, string>;

describe("muse.engine-session v1 shared contract", () => {
  for (const fixture of fixtures) {
    it(fixture.name, () => {
      const run = (): unknown => validateEngineSessionValue(fixture.kind, fixture.value);
      if (fixture.valid) expect(run()).toEqual(fixture.value); else expect(run).toThrowError(/INVALID_ENGINE_SESSION_CONTRACT/u);
    });
  }
  it("keeps schema digests stable and domain-separated", () => {
    const mapping: Record<string, EngineSessionSchemaKind> = {
      "adapter-manifest": "manifest", "probe-request": "probe-request", "probe-result": "probe-result",
      "open-session-request": "open-session-request", "session-handle": "session-handle", "session-event": "session-event"
    };
    const actual = Object.fromEntries(Object.entries(mapping).map(([file, kind]) => [file, engineSessionSchemaDigest(kind)]));
    expect(actual).toEqual(expectedDigests); expect(new Set(Object.values(actual)).size).toBe(6);
  });
});

describe("engine session state machine", () => {
  it("permits the view lifecycle", () => {
    const states = ["allocating", "materializing", "starting", "ready", "focused", "closing", "closed"] as const;
    for (let index = 0; index < states.length - 1; index++) assertEngineSessionTransition(states[index]!, states[index + 1]!, { writable: false });
    expect(isTerminalEngineSessionState("closed")).toBe(true);
  });
  it("permits dirty/commit only for writable sessions", () => {
    assertEngineSessionTransition("ready", "dirty", { writable: true });
    assertEngineSessionTransition("dirty", "committing", { writable: true });
    expect(() => assertEngineSessionTransition("ready", "dirty", { writable: false })).toThrowError(InvalidEngineSessionTransitionError);
  });
  it("rejects late resurrection from a terminal state", () => {
    expect(() => assertEngineSessionTransition("closed", "ready", { writable: false })).toThrowError(InvalidEngineSessionTransitionError);
  });
});
