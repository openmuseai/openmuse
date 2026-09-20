import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";
import {
  RESOURCE_PRESENTATION_FAMILY,
  RESOURCE_PRESENTATION_OPERATIONS,
  presentationOperationSchema,
  presentationOperationSchemaDigest,
  type PresentationOperationName
} from "../src/wire.js";

const expectedDigests = JSON.parse(
  await readFile(new URL("../fixtures/v2-ops/schema-digests.json", import.meta.url), "utf8")
) as Record<string, string>;
const contractDigests = JSON.parse(
  await readFile(new URL("../../contract-presentation/fixtures/v2/schema-digests.json", import.meta.url), "utf8")
) as Record<string, string>;
const readSchema = async (file: string): Promise<unknown> =>
  JSON.parse(await readFile(new URL(`../schemas/v2-ops/${file}`, import.meta.url), "utf8"));

const operations = Object.keys(RESOURCE_PRESENTATION_OPERATIONS) as PresentationOperationName[];

describe("published muse.resource-presentation operation schemas", () => {
  it("keeps the family and operation ids stable", () => {
    expect(RESOURCE_PRESENTATION_FAMILY).toBe("muse.resource-presentation");
    expect({ ...RESOURCE_PRESENTATION_OPERATIONS }).toEqual({
      request: "resource.presentation.request",
      status: "resource.presentation.status",
      cancel: "resource.presentation.cancel"
    });
  });

  it("moves the status/cancel documents into JSON without changing any digest", () => {
    const actual = Object.fromEntries(operations.flatMap(operation =>
      (["input", "output"] as const).map(side =>
        [`${RESOURCE_PRESENTATION_OPERATIONS[operation]}.${side}`, presentationOperationSchemaDigest(operation, side)]
      )
    ));
    expect(actual).toEqual(expectedDigests);
  });

  it("pins the contract-presentation digests the Host descriptor must declare", () => {
    expect(presentationOperationSchemaDigest("request", "input")).toBe(contractDigests["presentation-request"]);
    expect(presentationOperationSchemaDigest("request", "output")).toBe(contractDigests["presentation-receipt"]);
  });

  it("serves the published JSON documents verbatim", async () => {
    expect(presentationOperationSchema("status", "input")).toEqual(
      await readSchema("presentation-operation-status-input.schema.json")
    );
    expect(presentationOperationSchema("status", "output")).toEqual(
      await readSchema("presentation-operation-status-output.schema.json")
    );
    expect(presentationOperationSchema("cancel", "input")).toEqual(
      await readSchema("presentation-operation-status-input.schema.json")
    );
    expect(presentationOperationSchema("cancel", "output")).toEqual(
      await readSchema("presentation-operation-cancel-output.schema.json")
    );
  });

  it("keeps the embedded receipt resource self-contained for the Rust Host compiler", async () => {
    const canonical = await readFile(
      new URL("../../contract-presentation/schemas/v2/presentation-receipt.schema.json", import.meta.url),
      "utf8"
    ).then(text => JSON.parse(text) as unknown);
    for (const file of [
      "presentation-operation-status-output.schema.json",
      "presentation-operation-cancel-output.schema.json"
    ]) {
      const document = await readSchema(file) as { properties?: { receipt?: unknown } };
      // The embedded receipt carries its own `$id` + `$defs`, so its
      // `#/$defs/...` references resolve inside its own resource. Without the
      // `$id` the Rust Host schema compiler would reject the document.
      expect(document.properties?.receipt).toEqual(canonical);
    }
  });

  it("keeps status input shared by cancel and non-terminal status outputs receipt-free", async () => {
    const statusOutput = await readSchema("presentation-operation-status-output.schema.json") as {
      allOf?: readonly unknown[];
      required?: readonly string[];
    };
    expect(statusOutput.required).toEqual(["requestRef", "state", "updatedAt"]);
    expect(statusOutput.allOf).toHaveLength(1);
    expect(presentationOperationSchema("status", "input")).toEqual(presentationOperationSchema("cancel", "input"));
  });
});
