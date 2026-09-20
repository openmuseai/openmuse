# Registration handoff — @muse/dsh-client-ui-resource-reference

Two surfaces outside this package must gain it before a built app serves the
reference chip. Both are quoted verbatim for whoever owns those files.

## 1. Muse DSH composition patch (required)

`middlewares/dsh/plugins/dsh-appflowy/cordis.patch.yml` — insert under the
existing `- insert:` list, beside the `muse-client-ui-workspace-binding` row
(4-space row indent, as the neighbouring rows use):

```yaml
    - id: muse-client-ui-resource-reference
      name: '@muse/dsh-client-ui-resource-reference'
```

The Loader resolves row names from the profile `node_modules`, and the DSH
client module graph scans mounted `dsh.client` rows to decide which
`lib/client.js` artifacts the browser may request. Missing row ⇒ the composer
keeps pasting the raw Host text (the plugin never loads).

## 2. Windows closure staging (required for a built app)

`frontend/client/scripts/lib/muse_windows.py`, `VENDORED_PLUGIN_DIRS` — this
package ships a hand-written `lib/` with no build step, exactly like
`dsh-client-ui-workspace-binding`, so it must be staged into the closure:

```python
    (
        "plugins/dsh-client-ui-resource-reference",
        "@muse/dsh-client-ui-resource-reference",
    ),
```

Without it the row above cannot resolve from the packed closure and the panel
fails to mount the plugin.

Applied in the `frontend/client` working tree; listed here so the coordinator
can confirm it survives their packaging path.
