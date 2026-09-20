import { describe, expect, it } from "vitest";
import {
  isOpaqueResourceRef,
  MAX_OPAQUE_REF_LENGTH,
  MOUNT_RELATIVE_ANCHOR_PROVIDER,
  mountRelativeAnchor,
  mountRelativePath
} from "../src/ref.js";

describe("opaque resource references", () => {
  it("accepts the Host-minted grammar and refuses a device path", () => {
    expect(isOpaqueResourceRef("res.01HZ8Q")).toBe(true);
    expect(isOpaqueResourceRef("mount:one")).toBe(false);
    expect(isOpaqueResourceRef("C:\\work\\report.md")).toBe(false);
    expect(isOpaqueResourceRef("/home/user/report.md")).toBe(false);
    expect(isOpaqueResourceRef("a".repeat(MAX_OPAQUE_REF_LENGTH))).toBe(true);
    expect(isOpaqueResourceRef("a".repeat(MAX_OPAQUE_REF_LENGTH + 1))).toBe(false);
    expect(isOpaqueResourceRef(undefined)).toBe(false);
  });
});

describe("mount-relative locators", () => {
  it("names a child of the Mount as a POSIX path", () => {
    expect(mountRelativePath("C:\\work\\project", "C:\\work\\project\\deliverables\\out.md"))
      .toBe("deliverables/out.md");
  });

  it("names the Mount root as the empty path", () => {
    expect(mountRelativePath("C:\\work\\project", "C:\\work\\project")).toBe("");
  });

  it("refuses an entry outside the Mount", () => {
    expect(mountRelativePath("C:\\work\\project", "C:\\work\\project-extra\\out.md")).toBeUndefined();
    expect(mountRelativePath("C:\\work\\project", "C:\\elsewhere\\out.md")).toBeUndefined();
  });

  it("carries the locator without a device path", () => {
    const anchor = mountRelativeAnchor({ mountRef: "mount.one", path: "deliverables/out.md" });
    expect(anchor.provider).toBe(MOUNT_RELATIVE_ANCHOR_PROVIDER);
    expect(anchor.value).toEqual({ mountRef: "mount.one", path: "deliverables/out.md" });
    expect(JSON.stringify(anchor)).not.toContain(":\\");
  });
});
