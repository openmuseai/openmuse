/**
 * @muse/dsh-client-ui-workspace-binding — host half.
 *
 * The browser half owns the whole feature: it reads the binding panel surface
 * (`GET /muse/v1/workspace/binding`), follows its event stream, and posts the
 * active-Mount switch. Those routes are registered by the composition's panel
 * ingress (`@muse/dsh-appflowy/webview` on Desktop, `@muse/dsh-appflowy/parent-bridge`
 * on Web/Remote), so this host face has no service to provide and no route of
 * its own: it exists because the Loader mounts this package as a row, and the
 * client module graph only scans mounted rows for `dsh.client`.
 */

export const name = '@muse/dsh-client-ui-workspace-binding'

export function apply() {
  // Intentionally empty — see the module comment above.
}
