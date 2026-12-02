use crate::{
    Catalog, Config, Error, MAX_BYTES, MAX_WIRE_BYTES, Receipt, Resource, Store, TenantConfig,
    digest,
    plugins::{Registry, builtin_plugins},
    random_id, safe_name,
    worker::{self, Job},
};
use axum::{
    Json, Router,
    extract::{DefaultBodyLimit, Path, State},
    http::HeaderMap,
    routing::{get, post},
};
use base64::Engine;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::sync::{Semaphore, watch};

#[derive(Clone)]
struct ActiveCall {
    sender: watch::Sender<bool>,
    generation: u64,
    capability_hash: String,
}
#[derive(Clone)]
struct Lease {
    lease_ref: String,
    token_hash: String,
    tenant: TenantConfig,
    expires_at_ms: u64,
    revoked: bool,
}
pub struct Service {
    tenants: BTreeMap<String, TenantConfig>,
    admin_hash: String,
    lease_issuer_hash: Option<String>,
    store: Mutex<Store>,
    plugins: Registry,
    active: Mutex<BTreeMap<String, ActiveCall>>,
    pending: Mutex<BTreeSet<String>>,
    leases: Mutex<BTreeMap<String, Lease>>,
    semaphore: Semaphore,
    admission_limit: usize,
}
impl Service {
    pub fn new(config: &Config) -> Result<Arc<Self>, Error> {
        config.validate()?;
        Ok(Arc::new(Self {
            tenants: config
                .tenants
                .iter()
                .map(|t| (digest(t.token.as_bytes()), t.clone()))
                .collect(),
            admin_hash: digest(config.admin_token.as_bytes()),
            lease_issuer_hash: config
                .lease_issuer_token
                .as_ref()
                .map(|token| digest(token.as_bytes())),
            store: Mutex::new(Store::open(&config.data_dir)?),
            plugins: builtin_plugins(),
            active: Mutex::new(BTreeMap::new()),
            pending: Mutex::new(BTreeSet::new()),
            leases: Mutex::new(BTreeMap::new()),
            semaphore: Semaphore::new(config.worker_concurrency),
            admission_limit: config.queue_limit + config.worker_concurrency,
        }))
    }
    fn tenant(&self, headers: &HeaderMap) -> Result<TenantConfig, Error> {
        let hash = digest(bearer(headers)?.as_bytes());
        if let Some(tenant) = self.tenants.get(&hash) {
            return Ok(tenant.clone());
        }
        self.leases
            .lock()
            .map_err(|_| Error::internal())?
            .values()
            .find(|lease| {
                lease.token_hash == hash && !lease.revoked && lease.expires_at_ms > now_ms()
            })
            .map(|lease| lease.tenant.clone())
            .ok_or_else(|| Error::new(401, "CAPABILITY_EXPIRED_OR_REVOKED"))
    }
    fn resource(&self, tenant: &TenantConfig, id: &str) -> Result<Resource, Error> {
        let store = self.store.lock().map_err(|_| Error::internal())?;
        store
            .catalog
            .resources
            .get(id)
            .filter(|r| {
                r.tenant_id == tenant.tenant_id && tenant.workspace_ids.contains(&r.workspace_id)
            })
            .cloned()
            .ok_or_else(Error::not_found)
    }
    pub fn cancel_all(&self) {
        if let Ok(calls) = self.active.lock() {
            for call in calls.values() {
                let _ = call.sender.send(true);
            }
        }
    }
}
fn bearer(headers: &HeaderMap) -> Result<&str, Error> {
    headers
        .get("authorization")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .filter(|v| !v.is_empty())
        .ok_or_else(|| Error::new(401, "UNAUTHENTICATED"))
}
fn require(tenant: &TenantConfig, permission: &str) -> Result<(), Error> {
    if tenant.permissions.iter().any(|p| p == permission) {
        Ok(())
    } else {
        Err(Error::new(403, "PERMISSION_DENIED"))
    }
}

pub fn router(service: Arc<Service>) -> Router {
    Router::new().route("/health",get(||async{Json(json!({"service":"openmuse-shared-runtime","version":"1.0.4","agentRuntime":false,"protocolMajor":1}))}))
        .route("/v1/capabilities",get(capabilities)).route("/v1/resources",post(upload))
        .route("/v1/resources/{id}",get(read_resource)).route("/v1/calls",post(call))
        .route("/v1/leases",post(create_lease)).route("/v1/leases/{id}/release",post(release_lease))
        .route("/internal/v1/leases",post(issue_gateway_lease)).route("/internal/v1/leases/{id}/release",post(release_gateway_lease))
        .route("/v1/calls/{id}/cancel",post(cancel)).route("/v1/plugins/{id}/state",post(plugin_state))
        .layer(DefaultBodyLimit::max(MAX_WIRE_BYTES))
        .layer(axum::middleware::from_fn_with_state(service.clone(), audit)).with_state(service)
}
async fn audit(
    State(s): State<Arc<Service>>,
    request: axum::extract::Request,
    next: axum::middleware::Next,
) -> axum::response::Response {
    use axum::response::IntoResponse;
    let started = std::time::Instant::now();
    let tenant = s.tenant(request.headers()).ok().map(|t| t.tenant_id);
    let method = request.method().to_string();
    let path_hash = digest(request.uri().path().as_bytes());
    let mut response = next.run(request).await;
    if response.status().is_client_error()
        && !response
            .headers()
            .get("content-type")
            .is_some_and(|v| v.as_bytes().starts_with(b"application/json"))
    {
        let status = response.status().as_u16();
        response = match status {
            413 => Error::new(413, "INPUT_TOO_LARGE"),
            404 => Error::not_found(),
            405 => Error::new(405, "METHOD_NOT_ALLOWED"),
            _ => Error::invalid(),
        }
        .into_response();
    }
    let result = s.store.lock().map_err(|_| Error::internal()).and_then(|store| store.audit(&json!({"atMs":now_ms(),"tenantId":tenant,"method":method,"pathHash":path_hash,"status":response.status().as_u16(),"elapsedUs":started.elapsed().as_micros()})));
    if result.is_err() {
        return Error::internal().into_response();
    }
    response
}
fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LeaseRequest {
    workspace_id: String,
    ttl_ms: u64,
}
async fn create_lease(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Json(input): Json<LeaseRequest>,
) -> Result<Json<Value>, Error> {
    // Only configured principals may mint a lease; a delegated token cannot amplify itself.
    let hash = digest(bearer(&headers)?.as_bytes());
    let mut tenant = s
        .tenants
        .get(&hash)
        .cloned()
        .ok_or_else(|| Error::new(403, "DELEGATION_DENIED"))?;
    if !tenant.workspace_ids.contains(&input.workspace_id)
        || input.ttl_ms == 0
        || input.ttl_ms > 900000
    {
        return Err(Error::invalid());
    }
    tenant.workspace_ids = vec![input.workspace_id];
    tenant.token.clear();
    issue_lease(&s, tenant, input.ttl_ms)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct GatewayLeaseRequest {
    tenant_id: String,
    workspace_id: String,
    ttl_ms: u64,
}

fn require_issuer(service: &Service, headers: &HeaderMap) -> Result<(), Error> {
    let hash = digest(bearer(headers)?.as_bytes());
    if service.lease_issuer_hash.as_ref() == Some(&hash) {
        Ok(())
    } else {
        Err(Error::new(403, "DELEGATION_DENIED"))
    }
}

async fn issue_gateway_lease(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Json(input): Json<GatewayLeaseRequest>,
) -> Result<Json<Value>, Error> {
    require_issuer(&s, &headers)?;
    if !safe_name(&input.tenant_id, 64)
        || s.tenants
            .values()
            .any(|tenant| tenant.tenant_id == input.tenant_id)
        || !safe_name(&input.workspace_id, 64)
        || !(1..=900_000).contains(&input.ttl_ms)
    {
        return Err(Error::invalid());
    }
    issue_lease(
        &s,
        TenantConfig {
            tenant_id: input.tenant_id,
            token: String::new(),
            workspace_ids: vec![input.workspace_id],
            permissions: vec!["resource.read".into(), "resource.write".into()],
        },
        input.ttl_ms,
    )
}

fn issue_lease(s: &Service, tenant: TenantConfig, ttl_ms: u64) -> Result<Json<Value>, Error> {
    let token = random_id()?;
    let lease = Lease {
        lease_ref: random_id()?,
        token_hash: digest(token.as_bytes()),
        tenant,
        expires_at_ms: now_ms() + ttl_ms,
        revoked: false,
    };
    let mut leases = s.leases.lock().map_err(|_| Error::internal())?;
    leases.retain(|_, v| !v.revoked && v.expires_at_ms > now_ms());
    if leases.len() >= 256 {
        return Err(Error::new(429, "LEASE_CAPACITY_EXCEEDED"));
    }
    let response = json!({"leaseRef":lease.lease_ref,"capability":token,"expiresAtMs":lease.expires_at_ms,"generation":1,"workspaceId":lease.tenant.workspace_ids[0]});
    leases.insert(lease.lease_ref.clone(), lease);
    Ok(Json(response))
}
async fn release_lease(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, Error> {
    let tenant = s.tenant(&headers)?;
    let caller_hash = digest(bearer(&headers)?.as_bytes());
    let is_owner = s.tenants.contains_key(&caller_hash);
    revoke_lease(&s, &id, |lease| {
        lease.tenant.tenant_id == tenant.tenant_id && (is_owner || lease.token_hash == caller_hash)
    })
}

async fn release_gateway_lease(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, Error> {
    require_issuer(&s, &headers)?;
    revoke_lease(&s, &id, |lease| {
        !s.tenants
            .values()
            .any(|tenant| tenant.tenant_id == lease.tenant.tenant_id)
    })
}

fn revoke_lease(
    s: &Service,
    id: &str,
    can_revoke: impl Fn(&Lease) -> bool,
) -> Result<Json<Value>, Error> {
    // Cancellation/revocation and commit share this linearization lock.
    let active = s.active.lock().map_err(|_| Error::internal())?;
    let capability_hash = {
        let mut leases = s.leases.lock().map_err(|_| Error::internal())?;
        let lease = leases
            .get_mut(id)
            .filter(|lease| can_revoke(lease))
            .ok_or_else(Error::not_found)?;
        lease.revoked = true;
        lease.token_hash.clone()
    };
    for call in active
        .values()
        .filter(|c| c.capability_hash == capability_hash)
    {
        let _ = call.sender.send(true);
    }
    Ok(Json(json!({"leaseRef":id,"state":"released"})))
}
async fn capabilities(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
) -> Result<Json<Value>, Error> {
    let _ = s.tenant(&headers)?;
    let store = s.store.lock().map_err(|_| Error::internal())?;
    let disabled = &store.catalog.disabled_plugins;
    Ok(Json(
        json!({"protocolMajor":1,"plugins":s.plugins.values().map(|p|json!({"descriptor":p.descriptor(),"enabled":!disabled.contains(p.descriptor().id)})).collect::<Vec<_>>(),"unavailable":["office.convert","office.render","office.recalculate"]}),
    ))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Upload {
    workspace_id: String,
    media_type: String,
    content_base64: String,
}
async fn upload(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Json(input): Json<Upload>,
) -> Result<Json<Value>, Error> {
    let tenant = s.tenant(&headers)?;
    require(&tenant, "resource.write")?;
    if !tenant.workspace_ids.contains(&input.workspace_id) || !safe_name(&input.workspace_id, 64) {
        return Err(Error::new(403, "WORKSPACE_DENIED"));
    }
    if input.media_type.len() > 128 || input.media_type.is_empty() {
        return Err(Error::invalid());
    }
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(input.content_base64)
        .map_err(|_| Error::invalid())?;
    if bytes.len() > MAX_BYTES {
        return Err(Error::new(413, "INPUT_TOO_LARGE"));
    }
    let mut store = s.store.lock().map_err(|_| Error::internal())?;
    let revision = store.write_blob(&bytes)?;
    let resource = Resource {
        resource_ref: random_id()?,
        tenant_id: tenant.tenant_id,
        workspace_id: input.workspace_id,
        media_type: input.media_type,
        revision,
        size: bytes.len(),
    };
    let mut next = store.catalog.clone();
    next.resources
        .insert(resource.resource_ref.clone(), resource.clone());
    store.commit(next)?;
    Ok(Json(json!({"resource":resource})))
}
async fn read_resource(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, Error> {
    let tenant = s.tenant(&headers)?;
    require(&tenant, "resource.read")?;
    let resource = s.resource(&tenant, &id)?;
    let bytes = s
        .store
        .lock()
        .map_err(|_| Error::internal())?
        .read(&resource)?;
    Ok(Json(
        json!({"resource":resource,"contentBase64":base64::engine::general_purpose::STANDARD.encode(bytes)}),
    ))
}

#[derive(Clone, Deserialize, serde::Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Call {
    pub protocol_major: u32,
    pub request_id: String,
    pub idempotency_key: String,
    pub plugin_id: String,
    pub method: String,
    pub resource_ref: String,
    pub expected_revision: String,
    #[serde(default = "arguments")]
    pub arguments: Value,
    #[serde(default = "timeout_ms")]
    pub timeout_ms: u64,
}
fn arguments() -> Value {
    json!({})
}
fn timeout_ms() -> u64 {
    10000
}
struct Registration {
    service: Arc<Service>,
    call_key: String,
    receipt_key: String,
}
impl Drop for Registration {
    fn drop(&mut self) {
        if let Ok(mut a) = self.service.active.lock() {
            a.remove(&self.call_key);
        }
        if let Ok(mut p) = self.service.pending.lock() {
            p.remove(&self.receipt_key);
        }
    }
}

async fn call(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Json(input): Json<Call>,
) -> Result<Json<Value>, Error> {
    let tenant = s.tenant(&headers)?;
    if input.protocol_major != 1 {
        return Err(Error::new(409, "INCOMPATIBLE_PROTOCOL"));
    }
    if !safe_name(&input.request_id, 128)
        || !safe_name(&input.idempotency_key, 128)
        || input.timeout_ms == 0
        || input.timeout_ms > 60000
    {
        return Err(Error::invalid());
    }
    let plugin = s
        .plugins
        .get(&input.plugin_id)
        .ok_or_else(Error::unavailable)?;
    let descriptor = plugin.descriptor();
    let operation = descriptor
        .operations
        .iter()
        .find(|o| o.name == input.method)
        .ok_or_else(Error::unavailable)?;
    require(&tenant, &operation.required_permission.0)?;
    require(&tenant, "resource.read")?;
    let resource = s.resource(&tenant, &input.resource_ref)?;
    let receipt_key = digest(format!("{}:{}", tenant.tenant_id, input.idempotency_key).as_bytes());
    let fingerprint=digest(&serde_json::to_vec(&json!({"tenant":tenant.tenant_id,"plugin":input.plugin_id,"method":input.method,"resource":input.resource_ref,"revision":input.expected_revision,"arguments":input.arguments})).map_err(|_|Error::internal())?);
    {
        let store = s.store.lock().map_err(|_| Error::internal())?;
        if let Some(receipt) = store.catalog.receipts.get(&receipt_key) {
            if receipt.fingerprint != fingerprint {
                return Err(Error::new(409, "IDEMPOTENCY_CONFLICT"));
            }
            return Ok(Json(receipt.response.clone()));
        }
    }
    if resource.revision != input.expected_revision {
        return Err(Error::new(409, "REVISION_CONFLICT"));
    }
    if s.store
        .lock()
        .map_err(|_| Error::internal())?
        .catalog
        .disabled_plugins
        .contains(&input.plugin_id)
    {
        return Err(Error::unavailable());
    }
    let call_key = format!("{}:{}", tenant.tenant_id, input.request_id);
    let (sender, receiver) = watch::channel(false);
    {
        let mut active = s.active.lock().map_err(|_| Error::internal())?;
        if active.contains_key(&call_key) {
            return Err(Error::new(409, "REQUEST_IN_PROGRESS"));
        }
        if active.len() >= s.admission_limit {
            return Err(Error::new(429, "QUEUE_FULL"));
        }
        let mut pending = s.pending.lock().map_err(|_| Error::internal())?;
        if !pending.insert(receipt_key.clone()) {
            return Err(Error::new(409, "IDEMPOTENCY_IN_PROGRESS"));
        }
        active.insert(
            call_key.clone(),
            ActiveCall {
                sender: sender.clone(),
                generation: 1,
                capability_hash: digest(bearer(&headers)?.as_bytes()),
            },
        );
    }
    let _registration = Registration {
        service: s.clone(),
        call_key,
        receipt_key: receipt_key.clone(),
    };
    let deadline = tokio::time::Instant::now() + Duration::from_millis(input.timeout_ms);
    let mut queue_cancel = receiver.clone();
    let permit = tokio::select! {
        p=tokio::time::timeout_at(deadline,s.semaphore.acquire())=>p.map_err(|_|Error::new(504,"DEADLINE_EXCEEDED"))?.map_err(|_|Error::internal())?,
        _=queue_cancel.changed()=>return Err(Error::new(409,"CANCELLED")),
    };
    if *receiver.borrow() {
        return Err(Error::new(409, "CANCELLED"));
    }
    let bytes = s
        .store
        .lock()
        .map_err(|_| Error::internal())?
        .read(&resource)?;
    let result = worker::execute(
        Job {
            plugin_id: input.plugin_id.clone(),
            method: input.method.clone(),
            input_base64: base64::engine::general_purpose::STANDARD.encode(bytes),
            arguments: input.arguments.clone(),
        },
        deadline.saturating_duration_since(tokio::time::Instant::now()),
        receiver,
    )
    .await?;
    drop(permit);
    let mut committing = s.active.lock().map_err(|_| Error::internal())?;
    if *sender.borrow() {
        return Err(Error::new(409, "CANCELLED"));
    }
    // A job may have outlived its delegated capability while running or queued.
    let _ = s.tenant(&headers)?;
    let mut store = s.store.lock().map_err(|_| Error::internal())?;
    let current = store
        .catalog
        .resources
        .get(&resource.resource_ref)
        .ok_or_else(Error::not_found)?;
    if current.revision != resource.revision {
        return Err(Error::new(409, "REVISION_CONFLICT"));
    }
    let mut output_resource = resource.clone();
    if let Some(output) = result.output_base64 {
        if !operation.writes_resource {
            return Err(Error::internal());
        }
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(output)
            .map_err(|_| Error::internal())?;
        output_resource.revision = store.write_blob(&bytes)?;
        output_resource.size = bytes.len();
    }
    let response = json!({"requestId":input.request_id,"pluginId":input.plugin_id,"method":input.method,"resource":output_resource,"value":result.value});
    let mut next: Catalog = store.catalog.clone();
    next.resources
        .insert(output_resource.resource_ref.clone(), output_resource);
    if next.receipts.len() >= crate::MAX_RECEIPTS {
        if let Some(key) = next.receipts.keys().next().cloned() {
            next.receipts.remove(&key);
        }
    }
    next.receipts.insert(
        receipt_key,
        Receipt {
            fingerprint,
            response: response.clone(),
        },
    );
    store.commit(next)?;
    committing.remove(&_registration.call_key);
    Ok(Json(response))
}
async fn cancel(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, Error> {
    let tenant = s.tenant(&headers)?;
    let key = format!("{}:{id}", tenant.tenant_id);
    let active = s.active.lock().map_err(|_| Error::internal())?;
    let hash = digest(bearer(&headers)?.as_bytes());
    let call = active
        .get(&key)
        .filter(|call| s.tenants.contains_key(&hash) || call.capability_hash == hash)
        .ok_or_else(Error::not_found)?;
    call.sender.send(true).map_err(|_| Error::not_found())?;
    Ok(Json(
        json!({"requestId":id,"state":"cancelling","generation":call.generation}),
    ))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PluginState {
    enabled: bool,
}
async fn plugin_state(
    State(s): State<Arc<Service>>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(input): Json<PluginState>,
) -> Result<Json<Value>, Error> {
    if digest(bearer(&headers)?.as_bytes()) != s.admin_hash {
        return Err(Error::new(403, "PERMISSION_DENIED"));
    }
    if !s.plugins.contains_key(&id) {
        return Err(Error::unavailable());
    }
    let mut store = s.store.lock().map_err(|_| Error::internal())?;
    let mut next = store.catalog.clone();
    if input.enabled {
        next.disabled_plugins.remove(&id);
    } else {
        next.disabled_plugins.insert(id.clone());
    }
    store.commit(next)?;
    Ok(Json(json!({"pluginId":id,"enabled":input.enabled})))
}
