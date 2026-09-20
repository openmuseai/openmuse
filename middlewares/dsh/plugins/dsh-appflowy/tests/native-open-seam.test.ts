import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

/**
 * The Muse path opener replaces `SessionControllerInternals.openPath` on the live
 * Session Controller instance. That only intercepts a clicked panel path while
 * the Session Controller keeps reading the field per call, so this suite pins the
 * two statements of the vendored implementation the opener depends on. A vendor
 * update that inlines the opener call or reads the field once at construction
 * must fail here rather than silently reintroduce the native desktop opener.
 */
const here = dirname(fileURLToPath(import.meta.url));
const museRoot = join(here, "../../../../..");
const controllerSourcePath = join(
  museRoot,
  "vendors/deepseek-harness/packages/api/session-controller/src/index.ts"
);
const hasController = existsSync(controllerSourcePath);

describe.skipIf(!hasController)("native path opener seam", () => {
  const source = hasController ? readFileSync(controllerSourcePath, "utf8") : "";

  it("keeps openPath a constructor-filled field with a native default", () => {
    expect(source).toContain("this.openPath = internals.openPath ?? openNativePath");
    expect(source).toContain("this.canOpenPath = internals.canOpenPath");
  });

  it("reads openPath per call and wraps its failure for the Remote caller", () => {
    expect(source).toContain("await this.openPath(request.path, signal)");
    expect(source).toContain("`path open failed: ${error instanceof Error ? error.message : String(error)}`");
  });

  it("keeps the field writable from the instance the Remote gateway dispatches to", () => {
    const declaration = /private readonly openPath: \(path: string, signal: AbortSignal\) => Promise<void>/u.exec(source);
    expect(declaration, "openPath must stay an assignable own instance field").not.toBeNull();
  });
});
