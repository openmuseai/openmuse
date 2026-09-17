use muse_host_bridge_contract::{digest::digest_schema, json::JsonLimits};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const REQUEST_SCHEMA: &str = include_str!("../../schemas/v2/presentation-request.schema.json");
pub const ROUTE_DECISION_SCHEMA: &str = include_str!("../../schemas/v2/route-decision.schema.json");
pub const RECEIPT_SCHEMA: &str = include_str!("../../schemas/v2/presentation-receipt.schema.json");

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
}

#[derive(Debug, thiserror::Error)]
pub enum PresentationContractError {
    #[error("Presentation schema document is invalid")]
    Schema,
    #[error("Presentation value does not satisfy the v2 contract")]
    Invalid,
}

pub fn validate(
    kind: PresentationSchemaKind,
    value: &Value,
) -> Result<(), PresentationContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| PresentationContractError::Schema)?;
    let validator =
        jsonschema::validator_for(&schema).map_err(|_| PresentationContractError::Schema)?;
    if validator.is_valid(value) {
        Ok(())
    } else {
        Err(PresentationContractError::Invalid)
    }
}
pub fn schema_digest(kind: PresentationSchemaKind) -> Result<String, PresentationContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| PresentationContractError::Schema)?;
    digest_schema(
        &schema,
        JsonLimits {
            max_depth: 64,
            max_container_children: 4096,
        },
    )
    .map_err(|_| PresentationContractError::Schema)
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
