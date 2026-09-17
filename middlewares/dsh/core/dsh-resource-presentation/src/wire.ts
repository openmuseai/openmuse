import { digestSchema, HARD_LIMITS, snapshotJson, type JsonValue } from "@muse/host-bridge";
import { presentationSchemaDigest, presentationSchemaDocument } from "@muse/contract-presentation";

export const RESOURCE_PRESENTATION_FAMILY = "muse.resource-presentation";
export const RESOURCE_PRESENTATION_OPERATIONS = {
  request: "resource.presentation.request",
  status: "resource.presentation.status",
  cancel: "resource.presentation.cancel"
} as const;

const opaqueRef = { type: "string", pattern: "^[A-Za-z0-9._~-]{1,128}$" } as const;

const statusInput = {
  $schema: "https://json-schema.org/draft/2020-12/schema",
  type: "object",
  additionalProperties: false,
  required: ["requestRef"],
  properties: { requestRef: opaqueRef }
} as const;

const statusOutput = {
  $schema: "https://json-schema.org/draft/2020-12/schema",
  type: "object",
  additionalProperties: false,
  required: ["requestRef", "state", "updatedAt"],
  properties: {
    requestRef: opaqueRef,
    state: { enum: ["pending", "terminal", "unknown"] },
    updatedAt: { type: "integer", minimum: 0 },
    receipt: presentationSchemaDocument("receipt")
  },
  allOf: [{
    if: { properties: { state: { const: "terminal" } }, required: ["state"] },
    then: { required: ["receipt"] },
    else: { not: { required: ["receipt"] } }
  }]
} as const;

const cancelOutput = {
  $schema: "https://json-schema.org/draft/2020-12/schema",
  type: "object",
  additionalProperties: false,
  required: ["requestRef", "disposition", "updatedAt"],
  properties: {
    requestRef: opaqueRef,
    disposition: { enum: ["accepted", "already_terminal", "not_found"] },
    updatedAt: { type: "integer", minimum: 0 },
    receipt: presentationSchemaDocument("receipt")
  }
} as const;

export type PresentationOperationName = keyof typeof RESOURCE_PRESENTATION_OPERATIONS;

export const presentationOperationSchema = (
  operation: PresentationOperationName,
  side: "input" | "output"
): JsonValue => {
  if (operation === "request") {
    return side === "input" ? presentationSchemaDocument("request") : presentationSchemaDocument("receipt");
  }
  const limits = { maxDepth: HARD_LIMITS.maxJsonDepth, maxContainerChildren: HARD_LIMITS.maxContainerChildren };
  if (operation === "status") return snapshotJson(side === "input" ? statusInput : statusOutput, limits);
  return snapshotJson(side === "input" ? statusInput : cancelOutput, limits);
};

export const presentationOperationSchemaDigest = (
  operation: PresentationOperationName,
  side: "input" | "output"
): string => operation === "request"
  ? presentationSchemaDigest(side === "input" ? "request" : "receipt")
  : digestSchema(presentationOperationSchema(operation, side));
