use muse_host_bridge_contract::{digest::digest_schema, json::JsonLimits};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const MANIFEST_SCHEMA: &str = include_str!("../../schemas/v1/adapter-manifest.schema.json");
pub const PROBE_REQUEST_SCHEMA: &str = include_str!("../../schemas/v1/probe-request.schema.json");
pub const PROBE_RESULT_SCHEMA: &str = include_str!("../../schemas/v1/probe-result.schema.json");
pub const OPEN_REQUEST_SCHEMA: &str =
    include_str!("../../schemas/v1/open-session-request.schema.json");
pub const SESSION_HANDLE_SCHEMA: &str = include_str!("../../schemas/v1/session-handle.schema.json");
pub const SESSION_EVENT_SCHEMA: &str = include_str!("../../schemas/v1/session-event.schema.json");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EngineSessionSchemaKind {
    Manifest,
    ProbeRequest,
    ProbeResult,
    OpenSessionRequest,
    SessionHandle,
    SessionEvent,
}
impl EngineSessionSchemaKind {
    pub fn schema(self) -> &'static str {
        match self {
            Self::Manifest => MANIFEST_SCHEMA,
            Self::ProbeRequest => PROBE_REQUEST_SCHEMA,
            Self::ProbeResult => PROBE_RESULT_SCHEMA,
            Self::OpenSessionRequest => OPEN_REQUEST_SCHEMA,
            Self::SessionHandle => SESSION_HANDLE_SCHEMA,
            Self::SessionEvent => SESSION_EVENT_SCHEMA,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum EngineSessionContractError {
    #[error("EngineSession schema document is invalid")]
    Schema,
    #[error("EngineSession value does not satisfy the v1 contract")]
    Invalid,
}
pub fn validate(
    kind: EngineSessionSchemaKind,
    value: &Value,
) -> Result<(), EngineSessionContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| EngineSessionContractError::Schema)?;
    let validator =
        jsonschema::validator_for(&schema).map_err(|_| EngineSessionContractError::Schema)?;
    if validator.is_valid(value) {
        Ok(())
    } else {
        Err(EngineSessionContractError::Invalid)
    }
}
pub fn schema_digest(kind: EngineSessionSchemaKind) -> Result<String, EngineSessionContractError> {
    let schema: Value =
        serde_json::from_str(kind.schema()).map_err(|_| EngineSessionContractError::Schema)?;
    digest_schema(
        &schema,
        JsonLimits {
            max_depth: 64,
            max_container_children: 4096,
        },
    )
    .map_err(|_| EngineSessionContractError::Schema)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenEngineSessionRequestV1 {
    pub protocol: String,
    pub request_ref: String,
    pub attempt_ref: String,
    pub resource_ref: String,
    pub base_revision: String,
    pub mode: String,
    pub materialization: Value,
    pub surface: Value,
    pub anchor_hint: Option<Value>,
    pub generation: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineSessionHandleV1 {
    pub protocol: String,
    pub session_ref: String,
    pub surface_instance_ref: String,
    pub adapter_ref: String,
    pub resource_ref: String,
    pub base_revision: String,
    pub mode: String,
    pub generation: u64,
    pub state: String,
}
