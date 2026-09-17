import { Ajv2020, type ErrorObject, type ValidateFunction } from "ajv/dist/2020.js";
import * as formatsModule from "ajv-formats";
import type { FormatsPlugin } from "ajv-formats";
import { digestSchema, HARD_LIMITS, snapshotJson, type JsonValue } from "@muse/host-bridge";
import manifestSchema from "../schemas/v1/adapter-manifest.schema.json" with { type: "json" };
import probeRequestSchema from "../schemas/v1/probe-request.schema.json" with { type: "json" };
import probeResultSchema from "../schemas/v1/probe-result.schema.json" with { type: "json" };
import openRequestSchema from "../schemas/v1/open-session-request.schema.json" with { type: "json" };
import sessionHandleSchema from "../schemas/v1/session-handle.schema.json" with { type: "json" };
import sessionEventSchema from "../schemas/v1/session-event.schema.json" with { type: "json" };
import type { EngineSessionSchemaKind, EngineSessionWireValueV1 } from "./types.js";

const schemas = {
  manifest: manifestSchema, "probe-request": probeRequestSchema, "probe-result": probeResultSchema,
  "open-session-request": openRequestSchema, "session-handle": sessionHandleSchema, "session-event": sessionEventSchema
} as const;
const addFormats = formatsModule.default as unknown as FormatsPlugin;
const ajv = new Ajv2020({ allErrors: true, strict: true }); addFormats(ajv);
const traversalLimits = { maxDepth: HARD_LIMITS.maxJsonDepth, maxContainerChildren: HARD_LIMITS.maxContainerChildren };
const validators = new Map<EngineSessionSchemaKind, ValidateFunction>(Object.entries(schemas).map(([kind, schema]) => [kind as EngineSessionSchemaKind, ajv.compile(schema)]));

export class EngineSessionContractError extends Error {
  constructor(readonly code: "INVALID_ENGINE_SESSION_CONTRACT", readonly issues: readonly ErrorObject[]) {
    super(`${code}: ${issues.map(issue => `${issue.instancePath || "/"} ${issue.message ?? "invalid"}`).join("; ")}`);
  }
}
export const validateEngineSessionValue = <T extends EngineSessionWireValueV1>(kind: EngineSessionSchemaKind, value: unknown): T => {
  const validator = validators.get(kind);
  if (validator === undefined) throw new TypeError(`unknown EngineSession schema kind ${kind}`);
  if (!validator(value)) throw new EngineSessionContractError("INVALID_ENGINE_SESSION_CONTRACT", validator.errors ?? []);
  return snapshotJson(value, traversalLimits) as unknown as T;
};
export const engineSessionSchemaDigest = (kind: EngineSessionSchemaKind): string => digestSchema(schemas[kind]);
export const engineSessionSchemaDocument = (kind: EngineSessionSchemaKind): JsonValue => snapshotJson(schemas[kind], traversalLimits);
