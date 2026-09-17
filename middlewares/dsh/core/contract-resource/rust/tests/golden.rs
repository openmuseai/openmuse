use muse_resource_contract::{
    ResourceDescriptorV1, ResourceMaterializationV1, ResourceSchemaKind, schema_digest, validate,
};
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;

#[derive(Deserialize)]
struct Fixture {
    kind: String,
    valid: bool,
    value: Value,
}

fn kind(value: &str) -> ResourceSchemaKind {
    match value {
        "descriptor" => ResourceSchemaKind::Descriptor,
        "materialization" => ResourceSchemaKind::Materialization,
        "commit-request" => ResourceSchemaKind::CommitRequest,
        "commit-receipt" => ResourceSchemaKind::CommitReceipt,
        "event" => ResourceSchemaKind::Event,
        _ => panic!("unknown fixture kind"),
    }
}

#[test]
fn validates_every_shared_fixture() {
    let fixtures: Vec<Fixture> =
        serde_json::from_str(include_str!("../../fixtures/v1/messages.json")).unwrap();
    for fixture in fixtures {
        assert_eq!(
            validate(kind(&fixture.kind), &fixture.value).is_ok(),
            fixture.valid,
            "{}",
            fixture.kind
        );
    }
}

#[test]
fn rust_round_trips_typed_resource_values() {
    let fixtures: Vec<Fixture> =
        serde_json::from_str(include_str!("../../fixtures/v1/messages.json")).unwrap();
    let descriptor = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "descriptor")
        .unwrap();
    let typed: ResourceDescriptorV1 = serde_json::from_value(descriptor.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), descriptor.value);
    let materialization = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "materialization")
        .unwrap();
    let typed: ResourceMaterializationV1 =
        serde_json::from_value(materialization.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), materialization.value);
}

#[test]
fn rust_matches_typescript_schema_digests() {
    let expected: BTreeMap<String, String> =
        serde_json::from_str(include_str!("../../fixtures/v1/schema-digests.json")).unwrap();
    let cases = [
        ("resource-descriptor", ResourceSchemaKind::Descriptor),
        ("materialization", ResourceSchemaKind::Materialization),
        ("commit-request", ResourceSchemaKind::CommitRequest),
        ("commit-receipt", ResourceSchemaKind::CommitReceipt),
        ("resource-event", ResourceSchemaKind::Event),
    ];
    for (name, schema_kind) in cases {
        assert_eq!(schema_digest(schema_kind).unwrap(), expected[name]);
    }
}
