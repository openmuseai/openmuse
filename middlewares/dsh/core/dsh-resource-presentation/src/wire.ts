/**
 * Wire projection of the `muse.resource-presentation` (contract major 2)
 * operation schemas.
 *
 * The schema documents are published as JSON under `schemas/v2-ops/` so the
 * TypeScript DSH consumer and the Rust Host provider declare byte-identical
 * digests: `request`/`receipt` come from `@muse/contract-presentation`, and the
 * `status`/`cancel` documents are loaded from the published files instead of
 * being kept as inline TypeScript literals. Moving them did not change any
 * digest (see `fixtures/v2-ops/schema-digests.json`).
 */
import { digestSchema, HARD_LIMITS, snapshotJson, type JsonValue } from "@muse/host-bridge";
import { presentationSchemaDigest, presentationSchemaDocument } from "@muse/contract-presentation";
import statusInputSchema from "../schemas/v2-ops/presentation-operation-status-input.schema.json" with { type: "json" };
import statusOutputSchema from "../schemas/v2-ops/presentation-operation-status-output.schema.json" with { type: "json" };
import cancelOutputSchema from "../schemas/v2-ops/presentation-operation-cancel-output.schema.json" with { type: "json" };

/** Capability family served by this contract. */
export const RESOURCE_PRESENTATION_FAMILY = "muse.resource-presentation";

/** Operation ids of the family, keyed by the short DSH name. */
export const RESOURCE_PRESENTATION_OPERATIONS = {
  request: "resource.presentation.request",
  status: "resource.presentation.status",
  cancel: "resource.presentation.cancel"
} as const;

const limits = { maxDepth: HARD_LIMITS.maxJsonDepth, maxContainerChildren: HARD_LIMITS.maxContainerChildren };

/** Short operation name accepted by the schema helpers. */
export type PresentationOperationName = keyof typeof RESOURCE_PRESENTATION_OPERATIONS;

/**
 * Snapshot of one operation's request/response document.
 * @param operation - short operation name.
 * @param side - whether the input or the output document is requested.
 * @returns a lossless JSON snapshot of the published schema document.
 */
export const presentationOperationSchema = (
  operation: PresentationOperationName,
  side: "input" | "output"
): JsonValue => {
  if (operation === "request") {
    return side === "input" ? presentationSchemaDocument("request") : presentationSchemaDocument("receipt");
  }
  if (operation === "status") return snapshotJson(side === "input" ? statusInputSchema : statusOutputSchema, limits);
  return snapshotJson(side === "input" ? statusInputSchema : cancelOutputSchema, limits);
};

/**
 * Domain-separated schema digest the Host descriptor must declare.
 * @param operation - short operation name.
 * @param side - whether the input or the output schema is digested.
 */
export const presentationOperationSchemaDigest = (
  operation: PresentationOperationName,
  side: "input" | "output"
): string => operation === "request"
  ? presentationSchemaDigest(side === "input" ? "request" : "receipt")
  : digestSchema(presentationOperationSchema(operation, side));
