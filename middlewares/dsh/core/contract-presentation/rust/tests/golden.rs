use muse_presentation_contract::{
    OPERATION_DIGEST_FIXTURE, PresentationOperationSchema, PresentationReceiptV2,
    PresentationRequestV2, PresentationSchemaKind, schema_digest, validate, validate_operation,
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

#[test]
fn rust_matches_the_published_status_and_cancel_digests() {
    let expected: BTreeMap<String, String> =
        serde_json::from_str(OPERATION_DIGEST_FIXTURE).unwrap();
    assert_eq!(expected.len(), 6);
    for (operation, kind) in [
        ("resource.presentation.status.input", PresentationOperationSchema::StatusInput),
        ("resource.presentation.status.output", PresentationOperationSchema::StatusOutput),
        ("resource.presentation.cancel.input", PresentationOperationSchema::StatusInput),
        ("resource.presentation.cancel.output", PresentationOperationSchema::CancelOutput),
    ] {
        assert_eq!(kind.digest().unwrap(), expected[operation], "{operation}");
    }
    assert_eq!(
        expected["resource.presentation.request.input"],
        schema_digest(PresentationSchemaKind::Request).unwrap()
    );
    assert_eq!(
        expected["resource.presentation.request.output"],
        schema_digest(PresentationSchemaKind::Receipt).unwrap()
    );
}

#[test]
fn status_and_cancel_outputs_compile_and_admit_only_terminal_receipts() {
    let receipt = serde_json::json!({
        "protocol": "muse.presentation/receipt/v2",
        "receiptRef": "receipt.1",
        "requestRef": "request.1",
        "attemptRef": "attempt.1",
        "completedAt": 1,
        "traceRef": "trace.1",
        "result": "opened",
        "effectiveMode": "view",
        "selectedAdapterRef": "adapter.1",
        "resourceRef": "resource.1",
        "revision": "revision.1",
        "sessionRef": "session.1",
        "surfaceInstanceRef": "surface.1",
        "warnings": []
    });
    let terminal = serde_json::json!({
        "requestRef": "request.1", "state": "terminal", "updatedAt": 1, "receipt": receipt,
    });
    validate_operation(PresentationOperationSchema::StatusOutput, &terminal).unwrap();
    assert!(
        validate_operation(
            PresentationOperationSchema::StatusOutput,
            &serde_json::json!({"requestRef": "request.1", "state": "terminal", "updatedAt": 1}),
        )
        .is_err(),
        "a terminal status without a receipt must be rejected"
    );
    validate_operation(
        PresentationOperationSchema::StatusOutput,
        &serde_json::json!({"requestRef": "request.1", "state": "pending", "updatedAt": 1}),
    )
    .unwrap();
    assert!(
        validate_operation(
            PresentationOperationSchema::StatusOutput,
            &serde_json::json!({
                "requestRef": "request.1", "state": "pending", "updatedAt": 1, "receipt": receipt,
            }),
        )
        .is_err(),
        "a non-terminal status must not carry a receipt"
    );
    validate_operation(
        PresentationOperationSchema::CancelOutput,
        &serde_json::json!({
            "requestRef": "request.1", "disposition": "accepted", "updatedAt": 1, "receipt": receipt,
        }),
    )
    .unwrap();
    validate_operation(
        PresentationOperationSchema::StatusInput,
        &serde_json::json!({"requestRef": "request.1"}),
    )
    .unwrap();
    assert!(
        validate_operation(
            PresentationOperationSchema::StatusInput,
            &serde_json::json!({"requestRef": "request/1"}),
        )
        .is_err(),
        "the opaque request ref grammar rejects path separators"
    );
}
