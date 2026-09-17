# @muse/contract-presentation

Engine-neutral open/focus intent, route decision, and terminal receipt contract. Callers express desired behavior, never a raw path or forced engine id. The Host-owned orchestrator records the selected adapter and any fallback in the receipt.

`PresentationReceiptLedger` provides the F0 reference invariant for idempotent duplicate delivery: one `requestRef` can have only one terminal outcome.
