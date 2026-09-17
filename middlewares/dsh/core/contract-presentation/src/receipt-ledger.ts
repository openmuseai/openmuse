import { canonicalizeJson } from "@muse/host-bridge";
import type { PresentationReceiptV2 } from "./types.js";

export class PresentationReceiptConflictError extends Error {
  readonly code = "PRESENTATION_TERMINAL_CONFLICT";
}

/** Enforces the F0 invariant: one root request has exactly one terminal receipt. */
export class PresentationReceiptLedger {
  private readonly receipts = new Map<string, PresentationReceiptV2>();

  record(receipt: PresentationReceiptV2): PresentationReceiptV2 {
    const existing = this.receipts.get(receipt.requestRef);
    if (existing === undefined) {
      const snapshot = structuredClone(receipt);
      this.receipts.set(receipt.requestRef, snapshot);
      return structuredClone(snapshot);
    }
    const previous = canonicalizeJson(existing);
    const current = canonicalizeJson(receipt);
    if (previous.length !== current.length || previous.some((value, index) => value !== current[index])) {
      throw new PresentationReceiptConflictError();
    }
    return structuredClone(existing);
  }

  get(requestRef: string): PresentationReceiptV2 | undefined {
    const value = this.receipts.get(requestRef);
    return value === undefined ? undefined : structuredClone(value);
  }

  get size(): number { return this.receipts.size; }
}
