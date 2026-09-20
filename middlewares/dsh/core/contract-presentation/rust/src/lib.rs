use muse_host_bridge_contract::{digest::digest_schema, json::JsonLimits};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const REQUEST_SCHEMA: &str = include_str!("../../schemas/v2/presentation-request.schema.json");
pub const ROUTE_DECISION_SCHEMA: &str = include_str!("../../schemas/v2/route-decision.schema.json");
pub const RECEIPT_SCHEMA: &str = include_str!("../../schemas/v2/presentation-receipt.schema.json");

/// Operation-level `muse.resource-presentation` documents. They are published as
/// JSON by `@muse/dsh-resource-presentation` (`schemas/v2-ops/`) so the DSH wire
/// and this Host projection declare byte-identical digests. `status` and `cancel`
/// share one input document by contract.
pub const STATUS_INPUT_SCHEMA: &str = include_str!(
    "../../../dsh-resource-presentation/schemas/v2-ops/presentation-operation-status-input.schema.json"
);
pub const STATUS_OUTPUT_SCHEMA: &str = include_str!(
    "../../../dsh-resource-presentation/schemas/v2-ops/presentation-operation-status-output.schema.json"
);
pub const CANCEL_OUTPUT_SCHEMA: &str = include_str!(
    "../../../dsh-resource-presentation/schemas/v2-ops/presentation-operation-cancel-output.schema.json"
);

/// Digests pinned by the shared fixture; the Host descriptor must declare them.
pub const OPERATION_DIGEST_FIXTURE: &str =
    include_str!("../../../dsh-resource-presentation/fixtures/v2-ops/schema-digests.json");

const LIMITS: JsonLimits = JsonLimits {
    max_depth: 64,
    max_container_children: 10_000,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PresentationSchemaKind {
    Request,
    RouteDecision,
    Receipt,
}
impl PresentationSchemaKind {
    pub fn schema(self) -> &'static str {
        match self {
            Self::Request => REQUEST_SCHEMA,
            Self::RouteDecision => ROUTE_DECISION_SCHEMA,
            Self::Receipt => RECEIPT_SCHEMA,
        }
    }
    pub fn value(self) -> Result<Value, PresentationContractError> {
        serde_json::from_str(self.schema()).map_err(|_| PresentationContractError::Schema)
    }
}

/// Operation documents that are not part of the presentation value contract.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PresentationOperationSchema {
    StatusInput,
    StatusOutput,
    CancelOutput,
}
impl PresentationOperationSchema {
    pub fn schema(self) -> &'static str {
        match self {
            Self::StatusInput => STATUS_INPUT_SCHEMA,
            Self::StatusOutput => STATUS_OUTPUT_SCHEMA,
            Self::CancelOutput => CANCEL_OUTPUT_SCHEMA,
        }
    }
    pub fn value(self) -> Result<Value, PresentationContractError> {
        serde_json::from_str(self.schema()).map_err(|_| PresentationContractError::Schema)
    }
    /// `sha256:<hex>` over the JCS canonical form with the `muse-schema-v1\0`
    /// domain prefix. Must equal the value computed by the DSH TypeScript wire.
    pub fn digest(self) -> Result<String, PresentationContractError> {
        digest_schema(&self.value()?, LIMITS).map_err(|_| PresentationContractError::Schema)
    }
}

#[derive(Debug, thiserror::Error)]
pub enum PresentationContractError {
    #[error("Presentation schema document is invalid")]
    Schema,
    #[error("Presentation value does not satisfy the v2 contract")]
    Invalid,
}

fn validator(schema: &Value) -> Result<jsonschema::Validator, PresentationContractError> {
    jsonschema::validator_for(schema).map_err(|_| PresentationContractError::Schema)
}

pub fn validate(
    kind: PresentationSchemaKind,
    value: &Value,
) -> Result<(), PresentationContractError> {
    let schema = kind.value()?;
    if validator(&schema)?.is_valid(value) {
        Ok(())
    } else {
        Err(PresentationContractError::Invalid)
    }
}

/// Validate one `status`/`cancel` operation payload against its published document.
pub fn validate_operation(
    kind: PresentationOperationSchema,
    value: &Value,
) -> Result<(), PresentationContractError> {
    let schema = kind.value()?;
    if validator(&schema)?.is_valid(value) {
        Ok(())
    } else {
        Err(PresentationContractError::Invalid)
    }
}

pub fn schema_digest(kind: PresentationSchemaKind) -> Result<String, PresentationContractError> {
    digest_schema(&kind.value()?, LIMITS).map_err(|_| PresentationContractError::Schema)
}


#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PresentationRequestV2 {
    pub protocol: String,
    pub request_ref: String,
    pub resource_ref: String,
    pub disposition: String,
    pub requested_mode: String,
    pub anchor_hint: Option<Value>,
    pub placement_hint: String,
    pub cause: Value,
    pub requested_at: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PresentationReceiptV2 {
    pub protocol: String,
    pub receipt_ref: String,
    pub request_ref: String,
    pub attempt_ref: String,
    pub completed_at: u64,
    pub trace_ref: String,
    pub result: String,
    #[serde(flatten)]
    pub outcome: std::collections::BTreeMap<String, Value>,
}
