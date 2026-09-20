# Muse DSH AppFlowy Bundle

**Composition bundle, not a logical Plugin.** Workspace and markdown Domain live in `packages/plugins/appflowy-*`. `parent-bridge` is Web/Remote Tx only and does not register on Desktop. See [docs/ROLE.zh-CN.md](docs/ROLE.zh-CN.md) and [TECH.zh-CN.md](TECH.zh-CN.md).

This installable DSH bundle mounts the Muse Host Bridge and AppFlowy capability plugins. The default connector reads AppFlowy Core's private per-user launch descriptor and communicates with the Rust Host over an authenticated local UDS transport.

On startup it also registers a DSH workspace titled `AppFlowy` (cwd `~/.muse/dsh-workspaces/appflowy` unless `MUSE_APPFLOWY_DSH_WORKSPACE` is set). DSH's existing create / rename / delete remain available for every other workspace; the AppFlowy registration cannot be deleted. Documents still move through Muse tools, not as files in that directory.

## Panel click → Muse open (chain 1)

The production entry into the unified resource path is a file row in a turn's produced-files
card. The click runs: produced-files row → `owner.openFile` (`dsh-client-ui-deliverables`
`turn-deliverables.ts`) → `chatFileMentions.openFile` (`dsh-client-ui-chat` `apply.ts`) →
Remote `session.openWorkspacePath({ path })` → `SessionController.openWorkspacePath` →
`this.openPath(path, signal)`.

The Loader never fills `openPath`/`canOpenPath` — the launcher does — so the row
`muse-appflowy-opener` (`src/opener.ts`) supplies them. A Cordis patch row cannot rename or
replace an existing row (a row's `name` is a mismatch assertion, not a rename), so the opener
assigns both fields on the live `sessionController` instance at apply time and restores the
previous values on dispose.

Per click the opener resolves the path inside the applied Project Workspace binding
(`resolveWithinBinding`), expresses the result in the Host's coordinate system as
`{ mountRef, relativePath }`, and asks the Host to mint the opaque `resourceRef`
(`muse.resource-locator@1` / `resource.locator.resolve`, `src/locator.ts`). Only that opaque ref
crosses into the presentation request (`cause.kind` `dsh-deliverable`/`dsh-mention`/`dsh-card`);
a legacy `path` is accepted only as an input form, never as a request field, and no device path
reaches the Host. The opener presents through the composed UI consumer
(`ctx.resourceOpenClient.openDeliverable|openMention|openCard`) — its production caller — and
falls back to `openResource.request` when the consumer is absent.

Failures stay visible: the opener rejects with `<reasonCode>: <detail>`, `openWorkspacePath`
wraps that into a `gateway/internal` RemoteError, and the chat view's file-open dialog shows the
message. Codes: `NO_BINDING`, `OPEN_DENIED`, `MOUNT_READ_ONLY`, `MOUNT_NOT_IN_BINDING`,
`RESOURCE_REF_INVALID`, `PATH_REQUIRED`, `HOST_LOCATOR_UNAVAILABLE`, `HOST_UNAVAILABLE`,
`NO_SESSION_SCOPE`, `HOST_TIMEOUT`, plus the Host's own `error.code` from the locator or the
presentation provider.

Every resolved presentation also records `muse/resource-discovered` in the live Session, which is
the recency evidence the narrow `present_resource` tool requires; the patch therefore leaves
`muse-tool-resource-present` enabled.

## Development Fixture

`InProcessAppFlowyConnector` remains exported only for isolated Loader/model acceptance tests. It returns bounded fixture Markdown and is never selected by the production Cordis patch.
