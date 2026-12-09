//! Domain capabilities. The HTTP host only sees this registry contract.
use crate::{Error, MAX_BYTES, digest};
use openmuse_office_docx::{DocxLimits, export_simple, inspect_with_limits};
use openmuse_plugin_protocol::Permission;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::Arc;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Operation {
    pub name: &'static str,
    pub required_permission: Permission,
    pub writes_resource: bool,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Descriptor {
    pub id: &'static str,
    pub version: &'static str,
    pub protocol_major: u32,
    pub operations: Vec<Operation>,
    pub execution: &'static str,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PluginResult {
    pub value: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub output_base64: Option<String>,
}

pub trait CapabilityPlugin: Send + Sync {
    fn descriptor(&self) -> Descriptor;
    fn execute(&self, method: &str, input: &[u8], arguments: Value) -> Result<PluginResult, Error>;
}

pub type Registry = BTreeMap<String, Arc<dyn CapabilityPlugin>>;

pub fn builtin_plugins() -> Registry {
    let plugins: Vec<Arc<dyn CapabilityPlugin>> = vec![Arc::new(Office), Arc::new(FileDigest)];
    plugins
        .into_iter()
        .map(|plugin| (plugin.descriptor().id.to_string(), plugin))
        .collect()
}

fn operation(name: &'static str, permission: &str, writes_resource: bool) -> Operation {
    Operation {
        name,
        required_permission: Permission::new(permission),
        writes_resource,
    }
}

struct Office;
impl CapabilityPlugin for Office {
    fn descriptor(&self) -> Descriptor {
        Descriptor {
            id: "com.openmuse.office-docx",
            version: "1.0.4",
            protocol_major: 1,
            operations: vec![
                operation("inspect", "resource.read", false),
                operation("replace-paragraphs", "resource.write", true),
            ],
            execution: "isolated-process",
        }
    }

    fn execute(&self, method: &str, input: &[u8], arguments: Value) -> Result<PluginResult, Error> {
        let inspection = inspect_with_limits(
            input,
            DocxLimits {
                max_archive_bytes: MAX_BYTES,
                max_entry_bytes: 4 * 1024 * 1024,
                max_total_uncompressed_bytes: 16 * 1024 * 1024,
                max_entries: 512,
            },
        )
        .map_err(|_| Error::invalid_document())?;
        match method {
            "inspect" => {
                if arguments.as_object().is_none_or(|value| !value.is_empty()) {
                    return Err(Error::invalid());
                }
                Ok(PluginResult {
                    value: serde_json::to_value(inspection).map_err(|_| Error::internal())?,
                    output_base64: None,
                })
            }
            "replace-paragraphs" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Arguments {
                    paragraphs: Vec<String>,
                }
                let args: Arguments =
                    serde_json::from_value(arguments).map_err(|_| Error::invalid())?;
                if args.paragraphs.len() > 4096
                    || args.paragraphs.iter().map(String::len).sum::<usize>() > 1024 * 1024
                {
                    return Err(Error::invalid());
                }
                let output = export_simple(input, &args.paragraphs)
                    .map_err(|_| Error::invalid_document())?;
                if output.len() > MAX_BYTES {
                    return Err(Error::invalid());
                }
                use base64::Engine;
                Ok(PluginResult {
                    value: json!({"paragraphCount": args.paragraphs.len(), "profile": "simple-text"}),
                    output_base64: Some(base64::engine::general_purpose::STANDARD.encode(output)),
                })
            }
            _ => Err(Error::unavailable()),
        }
    }
}

struct FileDigest;
impl CapabilityPlugin for FileDigest {
    fn descriptor(&self) -> Descriptor {
        Descriptor {
            id: "com.openmuse.file-digest",
            version: "1.0.4",
            protocol_major: 1,
            operations: vec![operation("sha256", "resource.read", false)],
            execution: "isolated-process",
        }
    }

    fn execute(&self, method: &str, input: &[u8], arguments: Value) -> Result<PluginResult, Error> {
        if method != "sha256" {
            return Err(Error::unavailable());
        }
        if arguments.as_object().is_none_or(|value| !value.is_empty()) {
            return Err(Error::invalid());
        }
        Ok(PluginResult {
            value: json!({"sha256": digest(input), "size": input.len()}),
            output_base64: None,
        })
    }
}
