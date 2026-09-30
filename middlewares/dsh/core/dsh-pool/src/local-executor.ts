import { spawn, type ChildProcess } from "node:child_process";
import { request as httpRequest } from "node:http";
import type { Executor, InstanceHandle, InstanceSpec, InspectResult } from "./types.js";
import { extractLaunchToken } from "./tenant.js";

const children = new Map<string, ChildProcess>();

const probe = (port: number, path: string): Promise<boolean> =>
  new Promise(resolve => {
    const req = httpRequest({ host: "127.0.0.1", port, path, method: "GET", timeout: 500 }, res => {
      res.resume();
      resolve((res.statusCode ?? 500) < 500);
    });
    req.on("error", () => resolve(false));
    req.on("timeout", () => {
      req.destroy();
      resolve(false);
    });
    req.end();
  });

export class LocalProcessExecutor implements Executor {
  readonly kind = "local" as const;

  constructor(private readonly defaultCommand?: readonly string[]) {}

  async start(spec: InstanceSpec): Promise<InstanceHandle> {
    const argv = spec.command ?? this.defaultCommand ?? ["node", "-e", "process.stdin.resume()"];
    const child = spawn(argv[0] ?? "node", argv.slice(1), {
      cwd: spec.cwd,
      env: {
        ...process.env,
        ...spec.env,
        DSH_HOME: spec.homeDir,
        PORT: String(spec.port),
        DSH_LOOPBACK_PORT: String(spec.port),
        MUSE_REQUIRE_HOST_AUTH: "1"
      },
      stdio: ["ignore", "pipe", "pipe"]
    });
    let logs = "";
    child.stdout?.on("data", chunk => {
      logs += String(chunk);
    });
    child.stderr?.on("data", chunk => {
      logs += String(chunk);
    });
    const instanceRef = `inst.${spec.tenantHash}`;
    children.set(instanceRef, child);
    const startedAt = Date.now();
    const pid = child.pid;
    const pending: InstanceHandle = {
      instanceRef,
      executor: "local",
      port: spec.port,
      startedAt,
      nodeId: "local",
      ...(pid === undefined ? {} : { pid })
    };
    try {
      // A cold source-tree or packaged DSH boot can spend tens of seconds in
      // runtime verification before opening its loopback listener. The pool's
      // outer lifecycle already uses the same bounded three-minute budget.
      await this.waitReady(pending, 180_000);
    } catch (error) {
      children.delete(instanceRef);
      child.kill("SIGTERM");
      throw error;
    }
    return {
      ...pending,
      launchToken: extractLaunchToken(logs) ?? "local.dev"
    };
  }

  async stop(handle: InstanceHandle): Promise<void> {
    const child = children.get(handle.instanceRef);
    children.delete(handle.instanceRef);
    if (child === undefined || child.killed) return;
    child.kill("SIGTERM");
    await new Promise<void>(resolve => {
      const timer = setTimeout(() => {
        child.kill("SIGKILL");
        resolve();
      }, 2_000);
      child.once("exit", () => {
        clearTimeout(timer);
        resolve();
      });
    });
  }

  async inspect(handle: InstanceHandle): Promise<InspectResult> {
    const child = children.get(handle.instanceRef);
    if (child === undefined || child.exitCode !== null) return { alive: false };
    return { alive: true, rssBytes: 0 };
  }

  async waitReady(handle: InstanceHandle, timeoutMs: number): Promise<void> {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const child = children.get(handle.instanceRef);
      if (child !== undefined && child.exitCode !== null) {
        throw new Error(`INSTANCE_EXITED:${child.exitCode}`);
      }
      if (await probe(handle.port, "/muse/v1/parent-bridge/capabilities")) return;
      if (await probe(handle.port, "/")) return;
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    throw new Error("INSTANCE_START_TIMEOUT");
  }
}
