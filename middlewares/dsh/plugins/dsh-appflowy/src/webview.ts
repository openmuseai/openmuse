import type { Context } from "@deepseek-ai/cordis";
import type { Session } from "@deepseek-ai/dsh-session";
import type { DshWorkspaceRegistry } from "@muse/plugin-appflowy-workspace";
import { createHostResourceLocator, type HostResourceLocator } from "./locator.js";
import { registerWorkspacePanelRoutes, type PanelOpenResource, type PanelRouteServer } from "./panel-routes.js";
import { EMBEDDED_PATH_REWRITE_SCRIPT, relativizeEmbeddedRootPaths } from "./parent-bridge-runtime.js";

/**
 * WKWebView treats `/plugins/@scope/...` as a malformed URL (the `@` looks
 * like a userinfo delimiter), so classic `<script src>` loads fail.
 *
 * DSH's client-modules tap injects `window.__DSH_BOOT__` after `<head>`. This
 * plugin only depends on `webServer`, so our tap often runs *before* that
 * injection — a `replaceAll` on the raw index.html never sees the URLs.
 *
 * The inline script is therefore the real fix: it rewrites `__DSH_BOOT__`
 * entries and intercepts `HTMLScriptElement.src` / `setAttribute("src")`.
 * `replaceAll` still runs for the case where we are registered after the boot
 * tap. Node's `/plugins` handler `decodeURIComponent`s, so Chromium stays
 * compatible.
 *
 * The script body must not contain a raw `<` (HTML parser would treat it as a
 * tag) or `</script>`.
 */
export const SCOPED_PLUGIN_URL_PATCH_SCRIPT =
  "<script>(function(){" +
  "function encode(u){return String(u).split(\"/plugins/@\").join(\"/plugins/%40\");}" +
  "function patchBoot(){" +
  "var boot=window.__DSH_BOOT__;" +
  "if(!boot||!boot.entries||!boot.entries.length)return;" +
  "var i=0;while(i!==boot.entries.length){" +
  "var row=boot.entries[i];" +
  "if(row&&typeof row.url===\"string\")row.url=encode(row.url);" +
  "i+=1;}}" +
  "patchBoot();" +
  "var desc=Object.getOwnPropertyDescriptor(HTMLScriptElement.prototype,\"src\");" +
  "if(desc&&desc.set&&desc.get){" +
  "Object.defineProperty(HTMLScriptElement.prototype,\"src\",{" +
  "configurable:true,enumerable:true," +
  "get:function(){return desc.get.call(this);}," +
  "set:function(v){desc.set.call(this,encode(v));}" +
  "});}" +
  "var setAttr=Element.prototype.setAttribute;" +
  "Element.prototype.setAttribute=function(name,value){" +
  "if(String(name).toLowerCase()===\"src\")value=encode(value);" +
  "return setAttr.call(this,name,value);" +
  "};" +
  "})();</script>";

/**
 * The Windows panel hosts DSH through a WebView2 composition controller
 * (`webview_windows`), which blurs and immediately re-focuses the page around
 * every mouse press it forwards. DSH menus close on blur, so the menu unmounted
 * before the press reached the DOM and the click landed on whatever sat
 * underneath it: the model picker looked like it closed by itself and never
 * showed the provider/model list.
 *
 * Swallow the focus loss that has no related target while a menu is open — an
 * outside press or Escape still closes it. `window.chrome.webview` exists only
 * in a WebView2 host, so browser, WKWebView and Android WebView keep the
 * official DSH behavior. The script body must not contain a raw `<`.
 */
export const WEBVIEW_FOCUS_FLAP_PATCH_SCRIPT =
  "<script>(function(){" +
  "if(!(window.chrome&&window.chrome.webview))return;" +
  "function popupOpen(){" +
  "return !!(document.querySelector(\"[role=menu]\")||document.querySelector(\"[role=listbox]\"));}" +
  "document.addEventListener(\"focusout\",function(ev){" +
  "if(ev.relatedTarget!==null)return;" +
  "if(!popupOpen())return;" +
  "ev.stopPropagation();},true);" +
  "})();</script>";

export const encodeScopedPluginUrls = (html: string): string => {
  const encoded = relativizeEmbeddedRootPaths(html.replaceAll("/plugins/@", "/plugins/%40"));
  const head = encoded.indexOf("<head>");
  const injected = `${EMBEDDED_PATH_REWRITE_SCRIPT}${SCOPED_PLUGIN_URL_PATCH_SCRIPT}${WEBVIEW_FOCUS_FLAP_PATCH_SCRIPT}`;
  if (head === -1) return `${injected}${encoded}`;
  return `${encoded.slice(0, head + 6)}${injected}${encoded.slice(head + 6)}`;
};

type WebServer = {
  tapIndex(transform: (html: string) => string): () => void;
};

type HostContext = Context & {
  webServer: WebServer & Partial<PanelRouteServer>;
  get?: (name: string) => unknown;
};

export const name = "@muse/dsh-appflowy/webview";
export const inject = ["webServer"];

/**
 * Register the index taps and the Host binding panel routes.
 *
 * The panel routes live here rather than in `./parent-bridge` because that
 * ingress is Web/Mobile only (`parentBridgeEnabled`): Desktop hosts DSH inside
 * the Windows WebView2 panel, which loads this plugin on every platform. The
 * workspace registry is read through the optional service store, so the panel
 * still registers on a profile that does not compose it.
 */
export const apply = (ctx: Context): void => {
  const host = ctx as HostContext;
  const server = host.webServer;
  if (server?.tapIndex === undefined) {
    throw new Error("webServer.tapIndex is required to encode scoped plugin URLs for WKWebView");
  }
  if (server.register === undefined) {
    throw new Error("webServer.register is required for the workspace binding panel routes");
  }
  ctx.effect(
    () => server.tapIndex(encodeScopedPluginUrls),
    "muse.appflowy.encodeScopedPluginUrls"
  );
  // The locator is bound lazily to `ctx.museHost` at call time, so the panel
  // still registers on a profile that never composes the Host bridge; a click
  // there fails with a readable HOST_UNAVAILABLE instead of a missing route.
  // A composition may provide its own locator under the same service name.
  const locator = (host.get?.("resourceLocator") as HostResourceLocator | undefined)
    ?? createHostResourceLocator(ctx);
  ctx.effect(
    () => registerWorkspacePanelRoutes(
      server as PanelRouteServer,
      () => {
        const registry = host.get?.("workspaceRegistry");
        return registry === null || registry === undefined
          ? undefined
          : (registry as DshWorkspaceRegistry);
      },
      () => ({
        openResource: () => {
          const service = host.get?.("openResource");
          return service === null || service === undefined
            ? undefined
            : (service as PanelOpenResource);
        },
        locate: () => locator,
        session: sessionId => {
          const sessions = host.get?.("sessions") as { get?(id: string): Session | undefined } | undefined;
          return sessions?.get?.(sessionId);
        }
      })
    ),
    "muse.appflowy.workspacePanelRoutes"
  );
};
