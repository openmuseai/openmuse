import { Ajv2020, type ErrorObject, type ValidateFunction } from "ajv/dist/2020.js";
import * as formatsModule from "ajv-formats";
import type { FormatsPlugin } from "ajv-formats";
import { digestSchema, HARD_LIMITS, snapshotJson, type JsonValue } from "@muse/host-bridge";
import requestSchema from "../schemas/v2/presentation-request.schema.json" with { type: "json" };
import routeDecisionSchema from "../schemas/v2/route-decision.schema.json" with { type: "json" };
import receiptSchema from "../schemas/v2/presentation-receipt.schema.json" with { type: "json" };
import type { PresentationSchemaKind, PresentationWireValueV2 } from "./types.js";

const schemas = { request: requestSchema, "route-decision": routeDecisionSchema, receipt: receiptSchema } as const;
const addFormats = formatsModule.default as unknown as FormatsPlugin;
const ajv = new Ajv2020({ allErrors: true, strict: true });
addFormats(ajv);
const traversalLimits = { maxDepth: HARD_LIMITS.maxJsonDepth, maxContainerChildren: HARD_LIMITS.maxContainerChildren };
const validators = new Map<PresentationSchemaKind, ValidateFunction>(
  Object.entries(schemas).map(([kind, schema]) => [kind as PresentationSchemaKind, ajv.compile(schema)])
);

export class PresentationContractError extends Error {
  constructor(readonly code: "INVALID_PRESENTATION_CONTRACT", readonly issues: readonly ErrorObject[]) {
    super(`${code}: ${issues.map(issue => `${issue.instancePath || "/"} ${issue.message ?? "invalid"}`).join("; ")}`);
  }
}

export const validatePresentationValue = <T extends PresentationWireValueV2>(kind: PresentationSchemaKind, value: unknown): T => {
  const validator = validators.get(kind);
  if (validator === undefined) throw new TypeError(`unknown Presentation schema kind ${kind}`);
  if (!validator(value)) throw new PresentationContractError("INVALID_PRESENTATION_CONTRACT", validator.errors ?? []);
  return snapshotJson(value, traversalLimits) as unknown as T;
};

export const presentationSchemaDigest = (kind: PresentationSchemaKind): string => digestSchema(schemas[kind]);
export const presentationSchemaDocument = (kind: PresentationSchemaKind): JsonValue => snapshotJson(schemas[kind], traversalLimits);
