use muse_presentation_contract::{
    PresentationReceiptV2, PresentationRequestV2, PresentationSchemaKind, schema_digest, validate,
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
fn kind(value: &str) -> PresentationSchemaKind {
    match value {
        "request" => PresentationSchemaKind::Request,
        "route-decision" => PresentationSchemaKind::RouteDecision,
        "receipt" => PresentationSchemaKind::Receipt,
        _ => panic!("unknown fixture kind"),
    }
}

#[test]
fn validates_every_shared_fixture() {
    let fixtures: Vec<Fixture> =
        serde_json::from_str(include_str!("../../fixtures/v2/messages.json")).unwrap();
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
fn rust_round_trips_typed_request_and_receipt() {
    let fixtures: Vec<Fixture> =
        serde_json::from_str(include_str!("../../fixtures/v2/messages.json")).unwrap();
    let request = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "request")
        .unwrap();
    let typed: PresentationRequestV2 = serde_json::from_value(request.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), request.value);
    let receipt = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "receipt")
        .unwrap();
    let typed: PresentationReceiptV2 = serde_json::from_value(receipt.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), receipt.value);
}

#[test]
fn rust_matches_typescript_schema_digests() {
    let expected: BTreeMap<String, String> =
        serde_json::from_str(include_str!("../../fixtures/v2/schema-digests.json")).unwrap();
    for (name, kind) in [
        ("presentation-request", PresentationSchemaKind::Request),
        ("route-decision", PresentationSchemaKind::RouteDecision),
        ("presentation-receipt", PresentationSchemaKind::Receipt),
    ] {
        assert_eq!(schema_digest(kind).unwrap(), expected[name]);
    }
}
