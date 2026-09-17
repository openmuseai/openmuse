use muse_engine_session_contract::{
    EngineSessionHandleV1, EngineSessionSchemaKind, OpenEngineSessionRequestV1, schema_digest,
    validate,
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
fn kind(value: &str) -> EngineSessionSchemaKind {
    match value {
        "manifest" => EngineSessionSchemaKind::Manifest,
        "probe-request" => EngineSessionSchemaKind::ProbeRequest,
        "probe-result" => EngineSessionSchemaKind::ProbeResult,
        "open-session-request" => EngineSessionSchemaKind::OpenSessionRequest,
        "session-handle" => EngineSessionSchemaKind::SessionHandle,
        "session-event" => EngineSessionSchemaKind::SessionEvent,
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
fn rust_round_trips_typed_open_and_handle() {
    let fixtures: Vec<Fixture> =
        serde_json::from_str(include_str!("../../fixtures/v1/messages.json")).unwrap();
    let open = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "open-session-request")
        .unwrap();
    let typed: OpenEngineSessionRequestV1 = serde_json::from_value(open.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), open.value);
    let handle = fixtures
        .iter()
        .find(|item| item.valid && item.kind == "session-handle")
        .unwrap();
    let typed: EngineSessionHandleV1 = serde_json::from_value(handle.value.clone()).unwrap();
    assert_eq!(serde_json::to_value(typed).unwrap(), handle.value);
}

#[test]
fn rust_matches_typescript_schema_digests() {
    let expected: BTreeMap<String, String> =
        serde_json::from_str(include_str!("../../fixtures/v1/schema-digests.json")).unwrap();
    let cases = [
        ("adapter-manifest", EngineSessionSchemaKind::Manifest),
        ("probe-request", EngineSessionSchemaKind::ProbeRequest),
        ("probe-result", EngineSessionSchemaKind::ProbeResult),
        (
            "open-session-request",
            EngineSessionSchemaKind::OpenSessionRequest,
        ),
        ("session-handle", EngineSessionSchemaKind::SessionHandle),
        ("session-event", EngineSessionSchemaKind::SessionEvent),
    ];
    for (name, kind) in cases {
        assert_eq!(schema_digest(kind).unwrap(), expected[name]);
    }
}
