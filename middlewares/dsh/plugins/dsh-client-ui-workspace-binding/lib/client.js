/*!
 * @muse/dsh-client-ui-workspace-binding — client half.
 *
 * Lazy-CJS factory bundle served by the DSH web client module system. Registers
 * the Project Workspace binding chip into the Session header utilities:
 *
 *   - the chip names the binding: Project Workspace title · active Mount
 *     (`+ 只读` when the Host published that Mount read-only);
 *   - the switcher lists every Mount of that Project Workspace with its state
 *     (`bound` / `failed` + code), and pressing one switches the active Mount
 *     and opens a Session in that Mount's DSH workspace.
 *
 * Data source: the panel surface of `@muse/plugin-appflowy-workspace`, served by
 * the composition's panel ingress (`@muse/dsh-appflowy/webview` on Desktop):
 * `GET /muse/v1/workspace/binding`, `GET /muse/v1/workspace/binding/events`
 * (SSE), `POST /muse/v1/workspace/active`. The snapshot carries no device path
 * by design, so the switch targets the DSH workspace id the snapshot reports.
 *
 * Session navigation goes through the official client services: the active
 * Mount's `dshWorkspaceId` IS the branded `WorkspaceId`, so
 * `uiWorkspace.startSession(id)` focuses that workspace's blank Session or
 * creates one. `connectWorkspace` throws on an unknown id and `startSession`
 * swallows it, so the workspace list is checked first and a miss is surfaced
 * instead of silently doing nothing.
 *
 * UI: plain DOM controls styled with official `--dsw-*` tokens only, so light
 * and dark themes follow the app; the single stylesheet is dedupe-guarded.
 */
window.__ModuleLoader__.load({
  id: '@muse/dsh-client-ui-workspace-binding',
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;

    const React = require('react');
    const e = React.createElement;

    const BINDING_PATH = '/muse/v1/workspace/binding';
    const BINDING_EVENTS_PATH = '/muse/v1/workspace/binding/events';
    const ACTIVE_PATH = '/muse/v1/workspace/active';
    const SSE_EVENTS = ['snapshot', 'binding.applied', 'binding.rejected', 'mount.unavailable', 'mount.activated'];

    const CSS_TAG = 'muse-workspace-binding/client.css';
    const CSS = [
      '.mwb{position:relative;display:inline-flex;align-items:center}',
      '.mwb-chip{display:inline-flex;align-items:center;gap:6px;max-width:280px;padding:2px 8px;border:1px solid var(--dsw-alias-border-l2);border-radius:999px;background:var(--dsw-alias-bg-base);color:var(--dsw-alias-label-primary);font-size:12px;line-height:20px;cursor:pointer}',
      '.mwb-chip:hover{background:var(--dsw-alias-bg-layer-2)}',
      '.mwb-chip[aria-expanded="true"]{background:var(--dsw-alias-bg-layer-2)}',
      '.mwb-name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
      '.mwb-sep{color:var(--dsw-alias-label-tertiary)}',
      '.mwb-mount{color:var(--dsw-alias-label-secondary);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
      '.mwb-ro{color:var(--dsw-alias-label-tertiary)}',
      '.mwb-pop{position:fixed;z-index:1200;min-width:240px;max-height:320px;overflow:auto;padding:6px;border:1px solid var(--dsw-alias-border-l2);border-radius:10px;background:var(--dsw-alias-bg-base);box-shadow:var(--dsw-shadow-l2,0 8px 24px rgba(0,0,0,0.18))}',
      '.mwb-title{padding:4px 8px 6px;font-size:12px;line-height:18px;color:var(--dsw-alias-label-tertiary);border-bottom:1px solid var(--dsw-alias-border-l2);margin-bottom:4px}',
      '.mwb-row{display:flex;align-items:center;gap:8px;width:100%;padding:6px 8px;border:0;border-radius:8px;background:transparent;color:var(--dsw-alias-label-primary);font-size:13px;line-height:20px;text-align:left;cursor:pointer}',
      '.mwb-row:hover:enabled{background:var(--dsw-alias-bg-layer-2)}',
      '.mwb-row:disabled{cursor:default;color:var(--dsw-alias-label-tertiary)}',
      '.mwb-rowActive{background:var(--dsw-alias-bg-layer-2)}',
      '.mwb-rowName{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
      '.mwb-rowState{flex:none;font-size:12px;line-height:18px;color:var(--dsw-alias-label-tertiary)}',
      '.mwb-error{margin:4px 8px 2px;font-size:12px;line-height:18px;color:var(--dsw-alias-state-error-primary)}',
      '.mwb-note{padding:4px 8px;font-size:12px;line-height:18px;color:var(--dsw-alias-label-tertiary)}',
    ].join('\n');

    function mountStyles() {
      if (typeof document === 'undefined') return null;
      const selector = 'style[data-plugin-css="' + CSS_TAG + '"]';
      const existing = document.querySelector(selector);
      if (existing !== null) return existing;
      const tag = document.createElement('style');
      tag.dataset.plugin = '@muse/dsh-client-ui-workspace-binding';
      tag.dataset.pluginCss = CSS_TAG;
      tag.textContent = CSS;
      document.head.appendChild(tag);
      return tag;
    }

    /** Human label for one Mount row. */
    function mountState(mount) {
      if (mount.state !== 'bound') return '不可用' + (mount.code ? '（' + mount.code + '）' : '');
      return mount.readOnly ? '只读' : '可写';
    }

    function WorkspaceBindingChip(props) {
      const [snapshot, setSnapshot] = React.useState(null);
      const [open, setOpen] = React.useState(false);
      const [anchor, setAnchor] = React.useState(null);
      const [busy, setBusy] = React.useState(null);
      const [error, setError] = React.useState(null);
      const chipRef = React.useRef(null);
      const wrapRef = React.useRef(null);

      const refresh = React.useCallback(async () => {
        try {
          const response = await fetch(BINDING_PATH, { credentials: 'same-origin' });
          if (!response.ok) {
            setSnapshot(null);
            return;
          }
          setSnapshot(await response.json());
        } catch (failure) {
          setSnapshot(null);
        }
      }, []);

      React.useEffect(() => {
        void refresh();
        if (typeof EventSource === 'undefined') return undefined;
        const source = new EventSource(BINDING_EVENTS_PATH);
        const onEvent = () => { void refresh(); };
        for (const name of SSE_EVENTS) source.addEventListener(name, onEvent);
        return () => { source.close(); };
      }, [refresh]);

      React.useEffect(() => {
        if (!open || typeof document === 'undefined') return undefined;
        // Containment is tested against the wrapper, not the chip button: the
        // popover is a sibling of the button, so testing the button would treat
        // every row press as an outside press and close the switcher before its
        // click handler runs.
        const wrap = wrapRef.current;
        const onOutside = (event) => {
          if (wrap !== null && !wrap.contains(event.target)) setOpen(false);
        };
        const onKey = (event) => { if (event.key === 'Escape') setOpen(false); };
        const onMove = () => setOpen(false);
        document.addEventListener('mousedown', onOutside);
        document.addEventListener('keydown', onKey);
        window.addEventListener('resize', onMove);
        // Not capture-phase: a streaming conversation scrolls its own message
        // list continuously, and that must not close a switcher anchored to the
        // static session header.
        window.addEventListener('scroll', onMove);
        return () => {
          document.removeEventListener('mousedown', onOutside);
          document.removeEventListener('keydown', onKey);
          window.removeEventListener('resize', onMove);
          window.removeEventListener('scroll', onMove);
        };
      }, [open]);

      if (snapshot === null || !Array.isArray(snapshot.mounts) || snapshot.mounts.length === 0) return null;
      const mounts = snapshot.mounts;
      const active = mounts.find((mount) => mount.mountRef === snapshot.activeMountRef) || mounts[0];

      // The session header clips and stacks its children, so the popover is a
      // fixed layer anchored to the chip's live geometry instead.
      const toggle = () => {
        const chip = chipRef.current;
        if (chip !== null && typeof chip.getBoundingClientRect === 'function') {
          const rect = chip.getBoundingClientRect();
          const width = Math.min(360, Math.max(240, window.innerWidth - 16));
          setAnchor({
            top: rect.bottom + 6,
            left: Math.max(8, Math.min(rect.right - width, window.innerWidth - width - 8)),
            width,
          });
        }
        setOpen(!open);
      };

      const switchTo = async (mount) => {
        if (busy !== null) return;
        setBusy(mount.mountRef);
        setError(null);
        try {
          const response = await fetch(ACTIVE_PATH, {
            method: 'POST',
            credentials: 'same-origin',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify({ mountRef: mount.mountRef }),
          });
          const body = await response.json().catch(() => ({}));
          if (!response.ok || body.ok !== true) {
            setError(body.error ? body.error : '切换失败（' + response.status + '）');
            return;
          }
          await refresh();
          const target = mount.dshWorkspaceId;
          if (typeof target !== 'string' || target.length === 0) {
            setError('该 Mount 没有可用的 DSH 工作区');
            return;
          }
          const workspaces = props.workspaces;
          const items = workspaces && workspaces.list && workspaces.list.getSnapshot
            ? workspaces.list.getSnapshot().items || []
            : [];
          if (!items.some((item) => item.workspaceId === target)) {
            setError('该 Mount 的工作区还未出现在工作区列表，请稍后重试');
            return;
          }
          if (props.uiWorkspace && props.uiWorkspace.startSession) props.uiWorkspace.startSession(target);
          setOpen(false);
        } catch (failure) {
          setError(String(failure && failure.message ? failure.message : failure));
        } finally {
          setBusy(null);
        }
      };

      const children = [
        e('button', {
          key: 'chip',
          ref: chipRef,
          type: 'button',
          className: 'mwb-chip',
          'aria-expanded': open ? 'true' : 'false',
          title: 'Project Workspace 绑定：' + snapshot.title + ' · ' + active.displayName,
          onClick: toggle,
        },
          e('span', { key: 'name', className: 'mwb-name' }, snapshot.title),
          e('span', { key: 'sep', className: 'mwb-sep' }, '·'),
          e('span', { key: 'mount', className: 'mwb-mount' }, active.displayName),
          active.readOnly ? e('span', { key: 'ro', className: 'mwb-ro' }, '只读') : null),
      ];

      if (open) {
        const rows = mounts.map((mount) => {
          const isActive = mount.mountRef === snapshot.activeMountRef;
          return e('button', {
            key: mount.mountRef,
            type: 'button',
            className: 'mwb-row' + (isActive ? ' mwb-rowActive' : ''),
            disabled: mount.state !== 'bound' || busy !== null,
            onClick: () => { void switchTo(mount); },
          },
            e('span', { key: 'name', className: 'mwb-rowName' }, mount.displayName),
            e('span', { key: 'state', className: 'mwb-rowState' },
              busy === mount.mountRef ? '切换中…' : (isActive ? '当前 · ' + mountState(mount) : mountState(mount))));
        });
        children.push(e('div', {
          key: 'pop',
          className: 'mwb-pop',
          style: anchor === null ? undefined : { top: anchor.top + 'px', left: anchor.left + 'px', width: anchor.width + 'px' },
        },
          e('div', { key: 'title', className: 'mwb-title' },
            snapshot.title + '（绑定修订 ' + String(snapshot.bindingRevision) + '）'),
          ...rows,
          error !== null ? e('div', { key: 'error', className: 'mwb-error' }, error) : null,
          e('div', { key: 'note', className: 'mwb-note' }, '切换会更新 Host 绑定意图，并在该 Mount 的工作区打开会话。')));
      }

      return e('div', { className: 'mwb', ref: wrapRef }, ...children);
    }

    const inject = ['slots'];

    function apply(ctx) {
      const style = mountStyles();
      ctx.effect(() => () => {
        if (style !== null && style.parentNode !== null) style.remove();
      });
      const read = (name) => (typeof ctx.get === 'function' ? ctx.get(name) : undefined);
      ctx.slots.inject('conversation.session.header.utilities', () => ctx.slots.register({
        name: 'conversation.session.header.utilities',
        id: 'muse-workspace-binding',
        order: 30,
        inject: () => ({
          uiWorkspace: read('uiWorkspace'),
          workspaces: read('workspaces'),
        }),
      }, WorkspaceBindingChip));
    }

    exports.inject = inject;
    exports.apply = apply;
    return module.exports;
  },
});
