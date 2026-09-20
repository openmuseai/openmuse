//! Integration coverage for the `cancel.request` and `status.request` arms.
//!
//! Before Stage 03 both frames fell through to `TransportError::InvalidFrame`.
//! These tests drive the real dispatcher over a real registry and assert the
//! published `cancel.schema.json` / `status.schema.json` response shapes,
//! including the in-flight and terminal command states.

use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{SystemTime, UNIX_EPOCH},
};

use async_trait::async_trait;
use muse_host_registry::{
    AuthoritativeCaller, AuthorityError, AuthorityResolver, Cancellation, CapabilityProvider,
    Effect, HostCapabilityRegistry, Idempotency, InvocationAdmission, InvocationAuthorizer,
    OperationDescriptor, ProviderDescriptor, ProviderFailure, ProviderInvocation, RegistrationLease,
    RegistryConfig, RegistryError, ResolvedHostContext, SchemaDocument, ScopeHint,
};
use muse_host_runtime::{BridgeRequestDispatcher, RuntimeCallerResolver};
use muse_host_transport::{DesktopRequestHandler, TransportCancellation};
use serde_json::{Value, json};

const RUNTIME_INSTANCE: &str = "runtime.desktop.1";
const HOST_SESSION: &str = "host-session.1";
const HOST_GENERATION: &str = "generation.1";
const DESCRIPTOR_ID: &str = "descriptor.presentation";
const DESCRIPTOR_REVISION: &str = "revision.1";
const OPERATION_ID: &str = "test.presentation.open";

static REQUEST_COUNTER: AtomicU64 = AtomicU64::new(1);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .min(u64::MAX as u128) as u64
}

fn deadline() -> u64 {
    now_ms() + 60_000
}

fn request(kind: &str, host_session: Option<&str>, payload: Value) -> Value {
    let mut envelope = json!({
        "protocol": "muse-bridge",
        "major": 1,
        "minor": 0,
        "kind": kind,
        "requestId": format!("request.{}", REQUEST_COUNTER.fetch_add(1, Ordering::AcqRel)),
        "sentAt": now_ms(),
        "payload": payload
    });
    if let Some(host_session) = host_session {
        envelope["hostSessionId"] = json!(host_session);
    }
    envelope
}

#[derive(Default)]
struct FakeAuthority;

#[async_trait]
impl AuthorityResolver for FakeAuthority {
    async fn resolve(
        &self,
        caller: &AuthoritativeCaller,
        hint: Option<&ScopeHint>,
    ) -> Result<ResolvedHostContext, AuthorityError> {
        Ok(ResolvedHostContext {
            actor_ref: caller.actor_ref.clone(),
            scope_ref: hint
                .and_then(|hint| hint.refs.get("host.scope"))
                .cloned()
                .unwrap_or_else(|| "scope.default".into()),
            authority_epoch: 1,
            evidence: BTreeMap::new(),
        })
    }

    async fn revalidate(
        &self,
        caller: &AuthoritativeCaller,
        previous: &ResolvedHostContext,
    ) -> Result<ResolvedHostContext, AuthorityError> {
        Ok(ResolvedHostContext {
            actor_ref: caller.actor_ref.clone(),
            scope_ref: previous.scope_ref.clone(),
            authority_epoch: previous.authority_epoch,
            evidence: previous.evidence.clone(),
        })
    }
}

/// Admits every invocation, so the test can exercise a `local_write` command.
struct AllowAll;
impl std::fmt::Debug for AllowAll {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("AllowAll")
    }
}

#[async_trait]
impl InvocationAuthorizer for AllowAll {
    async fn authorize(&self, _: InvocationAdmission<'_>) -> Result<(), RegistryError> {
        Ok(())
    }
}

struct FakeCaller;

#[async_trait]
impl RuntimeCallerResolver for FakeCaller {
    async fn caller(&self, runtime_instance_id: &str) -> Result<AuthoritativeCaller, RegistryError> {
        if runtime_instance_id != RUNTIME_INSTANCE {
            return Err(RegistryError::BindingUnavailable);
        }
        Ok(AuthoritativeCaller {
            actor_ref: "actor.1".into(),
        })
    }
}

/// Provider that stays inside `invoke` until the test releases it, so the test
/// can observe and cancel an in-flight command. A cancellation always wins.
struct BlockingProvider {
    released: Arc<AtomicBool>,
    entered: Arc<AtomicBool>,
}

impl BlockingProvider {
    fn new(released: bool) -> Self {
        Self {
            released: Arc::new(AtomicBool::new(released)),
            entered: Arc::new(AtomicBool::new(false)),
        }
    }
}

#[async_trait]
impl CapabilityProvider for BlockingProvider {
    fn descriptor(&self) -> ProviderDescriptor {
        ProviderDescriptor {
            descriptor_id: DESCRIPTOR_ID.into(),
            revision: DESCRIPTOR_REVISION.into(),
            family_id: "test.presentation".into(),
            contract_major: 1,
            contract_minor: 0,
            operations: vec![OperationDescriptor {
                operation_id: OPERATION_ID.into(),
                effect: Effect::LocalWrite,
                input_schema: SchemaDocument::new(json!({"type": "object"})).expect("input schema"),
                output_schema: SchemaDocument::new(json!({"type": "object"})).expect("output schema"),
                cancellable: true,
                idempotency: Idempotency::Required,
            }],
            title: None,
            summary: None,
        }
    }

    async fn available(&self, _: &ResolvedHostContext) -> Result<bool, ProviderFailure> {
        Ok(true)
    }

    async fn invoke(
        &self,
        invocation: ProviderInvocation,
        _: ResolvedHostContext,
        cancellation: Cancellation,
    ) -> Result<Value, ProviderFailure> {
        self.entered.store(true, Ordering::Release);
        loop {
            if cancellation.is_cancelled() {
                return Err(ProviderFailure);
            }
            if self.released.load(Ordering::Acquire) {
                return Ok(json!({"echo": invocation.input}));
            }
            tokio::task::yield_now().await;
        }
    }
}

struct Harness {
    dispatcher: Arc<BridgeRequestDispatcher>,
    provider: Arc<BlockingProvider>,
    binding_id: String,
    host_session_id: String,
    #[allow(dead_code)]
    lease: RegistrationLease,
}

async fn harness(released: bool) -> Harness {
    let registry = Arc::new(HostCapabilityRegistry::new(
        Arc::new(FakeAuthority),
        RegistryConfig {
            invocation_authorizer: Arc::new(AllowAll),
            ..RegistryConfig::default()
        },
    ));
    let provider = Arc::new(BlockingProvider::new(released));
    let lease = registry
        .register(provider.clone())
        .await
        .expect("provider registration");
    let dispatcher = Arc::new(
        BridgeRequestDispatcher::new(
            registry,
            Arc::new(FakeCaller),
            HOST_GENERATION,
            HOST_SESSION,
        )
        .expect("dispatcher"),
    );
    let hello = dispatcher
        .handle(
            request(
                "hello.request",
                None,
                json!({
                    "runtime": {"kind": "desktop", "instanceId": RUNTIME_INSTANCE},
                    "versions": [{"major": 1, "minMinor": 0, "maxMinor": 0}],
                    "features": []
                }),
            ),
            RUNTIME_INSTANCE,
            TransportCancellation::default(),
        )
        .await
        .expect("hello");
    let host_session_id = hello["payload"]["value"]["hostSessionId"]
        .as_str()
        .expect("hostSessionId")
        .to_string();
    let bind = dispatcher
        .handle(
            request(
                "bind.request",
                Some(&host_session_id),
                json!({
                    "descriptorId": DESCRIPTOR_ID,
                    "descriptorRevision": DESCRIPTOR_REVISION,
                    "operationIds": [OPERATION_ID],
                    "deadlineAt": deadline()
                }),
            ),
            RUNTIME_INSTANCE,
            TransportCancellation::default(),
        )
        .await
        .expect("bind");
    assert_eq!(bind["payload"]["ok"], json!(true), "bind: {bind}");
    let binding_id = bind["payload"]["value"]["bindingId"]
        .as_str()
        .expect("bindingId")
        .to_string();
    Harness {
        dispatcher,
        provider,
        binding_id,
        host_session_id,
        lease,
    }
}

impl Harness {
    async fn call(&self, kind: &str, payload: Value) -> Value {
        self.dispatcher
            .handle(
                request(kind, Some(&self.host_session_id), payload),
                RUNTIME_INSTANCE,
                TransportCancellation::default(),
            )
            .await
            .unwrap_or_else(|error| panic!("{kind} failed at the transport: {error:?}"))
    }

    fn invoke_payload(&self, cancellation_id: &str, idempotency_key: &str) -> Value {
        json!({
            "traceId": "trace.1",
            "bindingId": self.binding_id.clone(),
            "operationId": OPERATION_ID,
            "input": {"value": 1},
            "deadlineAt": deadline(),
            "cancellationId": cancellation_id,
            "idempotencyKey": idempotency_key
        })
    }

    async fn await_provider_entry(&self) {
        for _ in 0..100_000 {
            if self.provider.entered.load(Ordering::Acquire) {
                return;
            }
            tokio::task::yield_now().await;
        }
        panic!("provider never entered invoke");
    }
}

/// An in-flight command is addressable, cancellable, and can never record
/// success afterwards.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn cancel_and_status_serve_an_in_flight_command() {
    let harness = harness(false).await;
    let binding_id = harness.binding_id.clone();
    let running = {
        let dispatcher = harness.dispatcher.clone();
        let payload = harness.invoke_payload("cancel.1", "idem.1");
        let host_session_id = harness.host_session_id.clone();
        tokio::spawn(async move {
            dispatcher
                .handle(
                    request("invoke.request", Some(&host_session_id), payload),
                    RUNTIME_INSTANCE,
                    TransportCancellation::default(),
                )
                .await
        })
    };
    harness.await_provider_entry().await;

    // `status` by `(bindingId, idempotencyKey)` reports the running command.
    let status = harness
        .call(
            "status.request",
            json!({
                "bindingId": binding_id.clone(),
                "idempotencyKey": "idem.1",
                "deadlineAt": deadline()
            }),
        )
        .await;
    assert_eq!(status["payload"]["ok"], json!(true), "status: {status}");
    let value = &status["payload"]["value"];
    assert_eq!(value["status"], json!("accepted"));
    assert!(value["statusRevision"].is_string());
    assert_eq!(
        value["receipt"]["bindingId"],
        json!(binding_id),
        "status must carry the bridge receipt"
    );
    assert_eq!(value["receipt"]["status"], json!("accepted"));

    // `cancel` by the invocation's `cancellationId` reaches the provider.
    let cancel = harness
        .call(
            "cancel.request",
            json!({"cancellationId": "cancel.1", "deadlineAt": deadline()}),
        )
        .await;
    assert_eq!(cancel["payload"]["ok"], json!(true), "cancel: {cancel}");
    assert_eq!(cancel["payload"]["value"], json!({"disposition": "accepted"}));
    assert!(harness.provider.entered.load(Ordering::Acquire));

    // The provider observes the cancellation and reports failure.
    let invoked = running.await.expect("invoke task");
    assert!(invoked.is_ok(), "the frame itself is answered: {invoked:?}");

    let status = harness
        .call(
            "status.request",
            json!({
                "bindingId": binding_id,
                "idempotencyKey": "idem.1",
                "deadlineAt": deadline()
            }),
        )
        .await;
    let value = &status["payload"]["value"];
    assert_eq!(value["status"], json!("cancelled"));
    assert_eq!(value["receipt"]["status"], json!("cancelled"));
}

/// A settled command reports its terminal receipt by `commandId`, is reported
/// `already_terminal` by `cancel`, and unknown identities answer honestly.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn status_and_cancel_serve_a_terminal_command() {
    let harness = harness(true).await;
    let invoked = harness
        .call("invoke.request", harness.invoke_payload("cancel.2", "idem.2"))
        .await;
    assert_eq!(invoked["payload"]["ok"], json!(true), "invoke: {invoked}");
    let command_id = invoked["payload"]["receipt"]["commandId"]
        .as_str()
        .expect("invoke receipt must carry commandId")
        .to_string();
    assert_eq!(
        invoked["payload"]["receipt"]["status"],
        json!("applied_local")
    );

    let status = harness
        .call(
            "status.request",
            json!({"commandId": command_id, "deadlineAt": deadline()}),
        )
        .await;
    assert_eq!(status["payload"]["ok"], json!(true), "status: {status}");
    let value = &status["payload"]["value"];
    assert_eq!(value["status"], json!("applied_local"));
    assert_eq!(value["statusRevision"], json!("revision.2"));
    assert_eq!(value["receipt"]["commandId"], json!(command_id));
    assert_eq!(value["receipt"]["idempotencyKey"], json!("idem.2"));

    let cancel = harness
        .call(
            "cancel.request",
            json!({"cancellationId": "cancel.2", "deadlineAt": deadline()}),
        )
        .await;
    assert_eq!(
        cancel["payload"]["value"],
        json!({"disposition": "already_terminal"})
    );

    let cancel = harness
        .call(
            "cancel.request",
            json!({"cancellationId": "cancel.unknown", "deadlineAt": deadline()}),
        )
        .await;
    assert_eq!(cancel["payload"]["value"], json!({"disposition": "not_found"}));

    let status = harness
        .call(
            "status.request",
            json!({"commandId": "command.404", "deadlineAt": deadline()}),
        )
        .await;
    assert_eq!(status["payload"]["ok"], json!(false));
    assert_eq!(status["payload"]["error"]["code"], json!("INPUT_INVALID"));
    assert_eq!(status["payload"]["error"]["retryable"], json!(false));
}
