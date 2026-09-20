# @muse/contract-presentation

Engine-neutral open/focus intent, route decision, and terminal receipt contract. Callers express desired behavior, never a raw path or forced engine id. The Host-owned orchestrator records the selected adapter and any fallback in the receipt.

`PresentationReceiptLedger` provides the F0 reference invariant for idempotent duplicate delivery: one `requestRef` can have only one terminal outcome.

The `rust/` crate is the Host-side projection of the same value contract. It also exposes the published `status`/`cancel` operation documents (`schemas/v2-ops/*.json` of `@muse/dsh-resource-presentation`) and the digest fixture, so a Host descriptor and the DSH wire cannot drift.
