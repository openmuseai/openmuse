# AppFlowy Workspace Plugin

Logical Plugin `muse.appflowy.workspace`. Applies the Host-published Project Workspace ↔ DSH Workspace binding (`muse.workspace/binding/v1`): one DSH workspace per Mount, active Mount first, read-only projections for Mounts without a local directory, legacy cleanup, and a receipt for the Host. The v0.5 hint file stays as the fallback for older Hosts.

It also lists AppFlowy folder views from the Host sidebar catalog (P0) or Cloud folder collab (P1) via `muse_workspace_list_views`, and never treats the DSH working directory as the page tree.

`ref.ts` holds the resource-reference vocabulary the open path shares with `@muse/dsh-appflowy`: the opaque-reference grammar (which refuses a path-shaped value), the device-path → mount-relative POSIX conversion, and the `muse.mount-relative-path/v1` anchor hint. The Host mints opaque references from that `{ mountRef, relativePath }` locator; DSH never mints one from a device path.

See [TECH.zh-CN.md](TECH.zh-CN.md).
