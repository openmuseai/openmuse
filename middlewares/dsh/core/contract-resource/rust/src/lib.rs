use muse_host_bridge_contract::{digest::digest_schema, json::JsonLimits};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const DESCRIPTOR_SCHEMA: &str =
    include_str!("../../schemas/v1/resource-descriptor.schema.json");
pub const MATERIALIZATION_SCHEMA: &str =
    include_str!("../../schemas/v1/materialization.schema.json");
pub const COMMIT_REQUEST_SCHEMA: &str = include_str!("../../schemas/v1/commit-request.schema.json");
pub const COMMIT_RECEIPT_SCHEMA: &str = include_str!("../../schemas/v1/commit-receipt.schema.json");
pub const EVENT_SCHEMA: &str = include_str!("../../schemas/v1/resource-event.schema.json");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResourceSchemaKind {
    Descriptor,
    Materialization,
    CommitRequest,
    CommitReceipt,
    Event,
}

impl ResourceSchemaKind {
    pub fn schema(self) -> &'static str {
        match self {
            Self::Descriptor => DESCRIPTOR_SCHEMA,
            Self::Materialization => MATERIALIZATION_SCHEMA,
            Self::CommitRequest => COMMIT_REQUEST_SCHEMA,
            Self::CommitReceipt => COMMIT_RECEIPT_SCHEMA,
            Self::Event => EVENT_SCHEMA,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum ResourceContractError {
    #[error("Resource schema document is invalid")]
    Schema,
    #[error("Resource value does not satisfy the v1 contract")]
    Invalid,
}

pub fn validate(kind: ResourceSchemaKind, value: &Value) -> Result<(), ResourceContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| ResourceContractError::Schema)?;
    let validator =
        jsonschema::validator_for(&schema).map_err(|_| ResourceContractError::Schema)?;
    if validator.is_valid(value) {
        Ok(())
    } else {
        Err(ResourceContractError::Invalid)
    }
}

pub fn schema_digest(kind: ResourceSchemaKind) -> Result<String, ResourceContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| ResourceContractError::Schema)?;
    digest_schema(
        &schema,
        JsonLimits {
            max_depth: 64,
            max_container_children: 4096,
        },
    )
    .map_err(|_| ResourceContractError::Schema)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResourceDescriptorV1 {
    pub protocol: String,
    pub resource_ref: String,
    pub revision: String,
    pub display_name: String,
    pub media_type: String,
    pub size_bytes: Option<u64>,
    pub format: Value,
    pub capabilities: Vec<String>,
    pub security: Value,
    pub extensions: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResourceMaterializationV1 {
    pub protocol: String,
    pub handle_ref: String,
    pub resource_ref: String,
    pub revision: String,
    pub consumer_adapter_ref: String,
    pub kind: String,
    pub access_mode: String,
    pub expires_at: u64,
    pub size_bytes: Option<u64>,
    pub digest: Option<String>,
}
