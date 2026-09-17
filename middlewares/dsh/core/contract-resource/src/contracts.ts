import { Ajv2020, type ErrorObject, type ValidateFunction } from "ajv/dist/2020.js";
import * as formatsModule from "ajv-formats";
import type { FormatsPlugin } from "ajv-formats";
import { digestSchema, HARD_LIMITS, snapshotJson, type JsonValue } from "@muse/host-bridge";
import descriptorSchema from "../schemas/v1/resource-descriptor.schema.json" with { type: "json" };
import materializationSchema from "../schemas/v1/materialization.schema.json" with { type: "json" };
import commitRequestSchema from "../schemas/v1/commit-request.schema.json" with { type: "json" };
import commitReceiptSchema from "../schemas/v1/commit-receipt.schema.json" with { type: "json" };
import eventSchema from "../schemas/v1/resource-event.schema.json" with { type: "json" };
import type { ResourceSchemaKind, ResourceWireValueV1 } from "./types.js";

const schemas = {
  descriptor: descriptorSchema,
  materialization: materializationSchema,
  "commit-request": commitRequestSchema,
  "commit-receipt": commitReceiptSchema,
  event: eventSchema
} as const;

const addFormats = formatsModule.default as unknown as FormatsPlugin;
const ajv = new Ajv2020({ allErrors: true, strict: true });
addFormats(ajv);
const traversalLimits = {
  maxDepth: HARD_LIMITS.maxJsonDepth,
  maxContainerChildren: HARD_LIMITS.maxContainerChildren
};
const validators = new Map<ResourceSchemaKind, ValidateFunction>(
  Object.entries(schemas).map(([kind, schema]) => [kind as ResourceSchemaKind, ajv.compile(schema)])
);

export class ResourceContractError extends Error {
  constructor(readonly code: "INVALID_RESOURCE_CONTRACT", readonly issues: readonly ErrorObject[]) {
    super(`${code}: ${issues.map(issue => `${issue.instancePath || "/"} ${issue.message ?? "invalid"}`).join("; ")}`);
  }
}

export const validateResourceValue = <T extends ResourceWireValueV1>(kind: ResourceSchemaKind, value: unknown): T => {
  const validator = validators.get(kind);
  if (validator === undefined) throw new TypeError(`unknown Resource schema kind ${kind}`);
  if (!validator(value)) throw new ResourceContractError("INVALID_RESOURCE_CONTRACT", validator.errors ?? []);
  return snapshotJson(value, traversalLimits) as unknown as T;
};

export const resourceSchemaDigest = (kind: ResourceSchemaKind): string => digestSchema(schemas[kind]);
export const resourceSchemaDocument = (kind: ResourceSchemaKind): JsonValue => snapshotJson(schemas[kind], traversalLimits);
