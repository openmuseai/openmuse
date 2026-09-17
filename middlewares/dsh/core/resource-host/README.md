# @muse/resource-host

Host-owned, format-neutral Resource runtime for provider registration, explicit resource binding, authority checks, materialization leases, optimistic commit, and replayable resource events.

```bash
pnpm install
pnpm check
```

The exported `MaterializedData` port is Host-local data plane state. It must never be serialized into Host Bridge messages or logs. Cross-boundary callers receive only `ResourceMaterializationV1` opaque handles.

`./testing` exports `FakeResourceProvider` for Host, DSH, and Surface integration tests. It is not a production storage provider.
