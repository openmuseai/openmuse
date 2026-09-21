/**
 * Panel ingress for the Host Project Workspace binding. Both surfaces share
 * these routes: the Desktop panel registers them from `./webview` (the Windows
 * panel hosts DSH inside a WebView2), and the Web/Mobile ingress registers them
 * from `./parent-bridge`. The payloads live in
 * `@muse/plugin-appflowy-workspace`, so no route interprets a binding itself,
 * and the resource-open intent lives in `./open-intent`, so the panel and the
 * Host path opener resolve and present through one implementation.
 */
import type { IncomingMessage, ServerResponse } from "node:http";
import {
  activateWorkspaceMount,
  encodeWorkspaceBindingSseFrame,
  subscribeWorkspaceBindingEvents,
  workspaceBindingSnapshot,
  type DshWorkspaceRegistry,
  WORKSPACE_PANEL_PATHS,
  SSE_HEARTBEAT_MS
} from "@muse/plugin-appflowy-workspace";
import {
  MAX_PANEL_BODY_BYTES,
  MuseOpenError,
  planOpenIntent,
  presentationRequestOf,
  recordOpenDiscovery,
  terminalReceipt,
  terminalStatusOf,
  TARGET_OPEN_TIMEOUT_MS,
  withDeadline,
  type OpenIntentReceipt,
  type PanelOpenResource,
  type PanelRouteServices
} from "./open-intent.js";

/** Route shape this module needs from the DSH web server. */
export interface PanelRouteServer {
  register(route: {
    readonly kind: "exact";
    readonly path: string;
    readonly handler: (req: IncomingMessage, res: ServerResponse) => void | Promise<void>;
  }): () => void;
}

export { MAX_PANEL_BODY_BYTES, TARGET_OPEN_TIMEOUT_MS };
export type { OpenIntentReceipt, PanelOpenResource, PanelRouteServices };

const nonEmptyString = (value: unknown): string | undefined =>
  typeof value === "string" && value.trim().length > 0 ? value : undefined;


/** Serialize one panel response; the body is built locally by these handlers. */
const writePanelJson = (res: ServerResponse, status: number, body: unknown): void => {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "content-length": Buffer.byteLength(payload),
    "cache-control": "no-store"
  });
  res.end(payload);
};

const readPanelBody = (req: IncomingMessage): Promise<string> =>
  new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on("data", chunk => {
      const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk));
      size += buffer.byteLength;
      if (size > MAX_PANEL_BODY_BYTES) {
        reject(new Error("PAYLOAD_TOO_LARGE"));
        req.destroy();
        return;
      }
      chunks.push(buffer);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });

/**
 * Register the binding panel routes: the applied binding snapshot, its event
 * stream, the active-Mount switch, and the `target.open` resource-open intent.
 * @param server - DSH web server.
 * @param registryOf - resolves the workspace registry at request time; the
 * Desktop panel plugin reads it through the optional service store.
 * @returns a disposer removing every route.
 */
export const registerWorkspacePanelRoutes = (
  server: PanelRouteServer,
  registryOf: () => DshWorkspaceRegistry | undefined,
  servicesOf: () => PanelRouteServices = () => ({})
): (() => void) => {
  const disposers = [
    server.register({
      kind: "exact",
      path: WORKSPACE_PANEL_PATHS.targetOpen,
      handler: async (req, res) => {
        if (req.method !== "POST") {
          writePanelJson(res, 405, { ok: false, error: "METHOD_NOT_ALLOWED" });
          return;
        }
        let body: Record<string, unknown> = {};
        try {
          const parsed: unknown = JSON.parse(await readPanelBody(req));
          body = parsed !== null && typeof parsed === "object" && !Array.isArray(parsed)
            ? (parsed as Record<string, unknown>)
            : {};
        } catch {
          writePanelJson(res, 400, { ok: false, error: "INVALID_JSON" });
          return;
        }
        // The identity is needed to mint the ref, so read it before planning.
        const sessionId = nonEmptyString(body.sessionId);
        const outcome = await planOpenIntent(body, {
          ...(servicesOf().locate === undefined ? {} : { locate: servicesOf().locate }),
          ...(sessionId === undefined ? {} : { identity: { sessionId } }),
          signal: AbortSignal.timeout(TARGET_OPEN_TIMEOUT_MS)
        });
        if (!outcome.ok) {
          writePanelJson(res, outcome.status, {
            ok: false,
            error: outcome.error,
            message: outcome.message,
            ...(outcome.via === undefined ? {} : { via: outcome.via }),
            ...(outcome.mountRef === undefined ? {} : { mountRef: outcome.mountRef }),
            ...(outcome.displayName === undefined ? {} : { displayName: outcome.displayName }),
            receipt: outcome.receipt
          });
          return;
        }
        const plan = outcome.plan;
        const scope = { mountRef: plan.mountRef, displayName: plan.displayName };
        const open = servicesOf().openResource?.();
        if (open === undefined) {
          writePanelJson(res, 200, {
            ok: true,
            intentRef: plan.intentRef,
            via: plan.via,
            ...scope,
            resourceRef: plan.resourceRef,
            receipt: terminalReceipt(plan.intentRef, "unsupported", plan.disposition, {
              ...scope,
              resourceRef: plan.resourceRef,
              reasonCode: "HOST_UNAVAILABLE"
            })
          });
          return;
        }
        if (sessionId === undefined) {
          writePanelJson(res, 200, {
            ok: true,
            intentRef: plan.intentRef,
            via: plan.via,
            ...scope,
            resourceRef: plan.resourceRef,
            receipt: terminalReceipt(plan.intentRef, "unsupported", plan.disposition, {
              ...scope,
              resourceRef: plan.resourceRef,
              reasonCode: "NO_SESSION_SCOPE"
            })
          });
          return;
        }
        const session = servicesOf().session?.(sessionId);
        if (session !== undefined) recordOpenDiscovery(session, plan);
        let receipt: OpenIntentReceipt;
        try {
          const answer = await withDeadline(
            open.request(presentationRequestOf(plan, { sessionRef: sessionId }), {
              channel: "ui",
              sessionId,
              workspaceScopeRef: plan.dshWorkspaceId,
              signal: AbortSignal.timeout(TARGET_OPEN_TIMEOUT_MS)
            }),
            TARGET_OPEN_TIMEOUT_MS + 1_000,
            "HOST_TIMEOUT"
          );
          const status = terminalStatusOf(answer);
          receipt = terminalReceipt(plan.intentRef, status.status, plan.disposition, {
            ...scope,
            resourceRef: plan.resourceRef,
            ...(status.reasonCode === undefined ? {} : { reasonCode: status.reasonCode })
          });
        } catch (error) {
          const code = error instanceof MuseOpenError ? error.code
            : error instanceof Error ? error.name : "HOST_INVOCATION_FAILED";
          receipt = terminalReceipt(plan.intentRef, code === "HOST_TIMEOUT" ? "timed-out" : "failed", plan.disposition, {
            ...scope,
            resourceRef: plan.resourceRef,
            reasonCode: code
          });
        }
        writePanelJson(res, 200, {
          ok: true,
          intentRef: plan.intentRef,
          via: plan.via,
          ...scope,
          resourceRef: plan.resourceRef,
          receipt
        });
      }
    }),
    server.register({
      kind: "exact",
      path: WORKSPACE_PANEL_PATHS.binding,
      handler: (req, res) => {
        if (req.method !== "GET") {
          writePanelJson(res, 405, { ok: false, error: "METHOD_NOT_ALLOWED" });
          return;
        }
        const snapshot = workspaceBindingSnapshot();
        if (!snapshot.ok) {
          writePanelJson(res, snapshot.status, { ok: false, error: snapshot.error });
          return;
        }
        writePanelJson(res, snapshot.status, snapshot.body);
      }
    }),
    server.register({
      kind: "exact",
      path: WORKSPACE_PANEL_PATHS.events,
      handler: (req, res) => {
        if (req.method !== "GET") {
          writePanelJson(res, 405, { ok: false, error: "METHOD_NOT_ALLOWED" });
          return;
        }
        res.writeHead(200, {
          "content-type": "text/event-stream; charset=utf-8",
          "cache-control": "no-cache, no-store",
          connection: "keep-alive",
          "x-accel-buffering": "no"
        });
        res.write(": muse workspace binding stream\n\n");
        const snapshot = workspaceBindingSnapshot();
        if (snapshot.ok) {
          res.write(encodeWorkspaceBindingSseFrame("snapshot", snapshot.body));
        }
        let closed = false;
        let unsubscribe: (() => void) | undefined;
        const heartbeat = setInterval(() => {
          if (!closed) res.write(encodeWorkspaceBindingSseFrame("ping"));
        }, SSE_HEARTBEAT_MS);
        heartbeat.unref?.();
        const finish = (): void => {
          if (closed) return;
          closed = true;
          clearInterval(heartbeat);
          unsubscribe?.();
        };
        try {
          unsubscribe = subscribeWorkspaceBindingEvents(event => {
            if (closed) return;
            res.write(encodeWorkspaceBindingSseFrame(event.event, {
              at: event.at,
              detail: event.detail
            }));
          });
        } catch {
          res.write(encodeWorkspaceBindingSseFrame("error", { error: "TOO_MANY_SUBSCRIBERS" }));
          finish();
          res.end();
          return;
        }
        res.on("close", finish);
        res.on("error", finish);
        req.on("close", finish);
      }
    }),
    server.register({
      kind: "exact",
      path: WORKSPACE_PANEL_PATHS.active,
      handler: async (req, res) => {
        if (req.method !== "POST") {
          writePanelJson(res, 405, { ok: false, error: "METHOD_NOT_ALLOWED" });
          return;
        }
        const registry = registryOf();
        if (registry === undefined) {
          writePanelJson(res, 503, { ok: false, error: "REGISTRY_UNAVAILABLE" });
          return;
        }
        let body: Record<string, unknown> | undefined;
        try {
          const parsed: unknown = JSON.parse(await readPanelBody(req));
          body = parsed !== null && typeof parsed === "object" && !Array.isArray(parsed)
            ? (parsed as Record<string, unknown>)
            : undefined;
        } catch {
          writePanelJson(res, 400, { ok: false, error: "INVALID_JSON" });
          return;
        }
        const result = await activateWorkspaceMount(registry, body?.mountRef);
        if (!result.ok) {
          writePanelJson(res, result.status, { ok: false, error: result.error });
          return;
        }
        writePanelJson(res, result.status, result.body);
      }
    })
  ];
  return () => {
    for (const dispose of disposers) dispose();
  };
};
