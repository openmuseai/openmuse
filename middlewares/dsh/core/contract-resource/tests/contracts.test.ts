import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";
import { resourceSchemaDigest, validateResourceValue, type ResourceSchemaKind } from "../src/index.js";

interface Fixture {
  readonly name: string;
  readonly kind: ResourceSchemaKind;
  readonly valid: boolean;
  readonly value: unknown;
}

const fixtures = JSON.parse(
  await readFile(new URL("../fixtures/v1/messages.json", import.meta.url), "utf8")
) as Fixture[];
const expectedDigests = JSON.parse(
  await readFile(new URL("../fixtures/v1/schema-digests.json", import.meta.url), "utf8")
) as Record<string, string>;

describe("muse.resource v1 shared contract", () => {
  for (const fixture of fixtures) {
    it(fixture.name, () => {
      const run = (): unknown => validateResourceValue(fixture.kind, fixture.value);
      if (fixture.valid) expect(run()).toEqual(fixture.value);
      else expect(run).toThrowError(/INVALID_RESOURCE_CONTRACT/u);
    });
  }

  it("keeps schema digests stable and domain-separated", () => {
    const kinds: ResourceSchemaKind[] = ["descriptor", "materialization", "commit-request", "commit-receipt", "event"];
    const fileKeys = ["resource-descriptor", "materialization", "commit-request", "commit-receipt", "resource-event"];
    const actual = Object.fromEntries(fileKeys.map((key, index) => [key, resourceSchemaDigest(kinds[index]!)]));
    expect(actual).toEqual(expectedDigests);
    expect(new Set(Object.values(actual)).size).toBe(kinds.length);
  });
});

describe("resource control-plane secrecy", () => {
  it("contains only opaque handles, never materialized paths or bearer URLs", () => {
    const encoded = JSON.stringify(fixtures.filter(fixture => fixture.valid));
    expect(encoded).not.toContain("file://");
    expect(encoded).not.toContain("/Users/");
    expect(encoded).not.toContain("accessToken");
    expect(encoded).not.toContain("bearerToken");
  });
});
