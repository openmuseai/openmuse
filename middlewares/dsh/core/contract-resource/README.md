# @muse/contract-resource

Format-neutral Resource Authority wire contract. JSON Schema files are authoritative; TypeScript and Rust consume the same golden fixtures and schema digests.

The control-plane contract intentionally carries opaque resource/materialization references only. It never carries local paths, bearer URLs, document ASTs, PTY bytes, or engine-specific mutation formats.

```bash
pnpm install
pnpm digest:update
pnpm check
```

`extensions.ontologyProjectionEligible` is a reserved inert hint. No Ontology Runtime is required or implemented in F0.
