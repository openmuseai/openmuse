import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";
import { PresentationReceiptConflictError, PresentationReceiptLedger, presentationSchemaDigest, validatePresentationValue, type PresentationReceiptV2, type PresentationSchemaKind } from "../src/index.js";

interface Fixture { readonly name: string; readonly kind: PresentationSchemaKind; readonly valid: boolean; readonly value: unknown }
const fixtures = JSON.parse(await readFile(new URL("../fixtures/v2/messages.json", import.meta.url), "utf8")) as Fixture[];
const expectedDigests = JSON.parse(await readFile(new URL("../fixtures/v2/schema-digests.json", import.meta.url), "utf8")) as Record<string, string>;

describe("muse.presentation v2 shared contract", () => {
  for (const fixture of fixtures) {
    it(fixture.name, () => {
      const run = (): unknown => validatePresentationValue(fixture.kind, fixture.value);
      if (fixture.valid) expect(run()).toEqual(fixture.value); else expect(run).toThrowError(/INVALID_PRESENTATION_CONTRACT/u);
    });
  }
  it("keeps schema digests stable and domain-separated", () => {
    const actual = {
      "presentation-request": presentationSchemaDigest("request"),
      "route-decision": presentationSchemaDigest("route-decision"),
      "presentation-receipt": presentationSchemaDigest("receipt")
    };
    expect(actual).toEqual(expectedDigests);
    expect(new Set(Object.values(actual)).size).toBe(3);
  });
});

describe("terminal receipt ledger", () => {
  const receipt = fixtures.find(item => item.valid && item.kind === "receipt")!.value as PresentationReceiptV2;
  it("returns the same receipt for an exact duplicate", () => {
    const ledger = new PresentationReceiptLedger();
    expect(ledger.record(receipt)).toEqual(receipt);
    expect(ledger.record(structuredClone(receipt))).toEqual(receipt);
    expect(ledger.size).toBe(1);
  });
  it("treats a differently ordered JSON object as the same receipt", () => {
    const ledger = new PresentationReceiptLedger(); ledger.record(receipt);
    const reordered = Object.fromEntries(Object.entries(receipt).reverse()) as unknown as PresentationReceiptV2;
    expect(ledger.record(reordered)).toEqual(receipt);
    expect(ledger.size).toBe(1);
  });
  it("rejects a second terminal outcome for the same root request", () => {
    const ledger = new PresentationReceiptLedger(); ledger.record(receipt);
    expect(() => ledger.record({ ...receipt, completedAt: receipt.completedAt + 1 })).toThrowError(PresentationReceiptConflictError);
  });
});
