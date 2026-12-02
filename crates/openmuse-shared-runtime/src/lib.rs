//! Shared, DSH-independent capabilities with a small filesystem authority adapter.
//! This local adapter is single-server; distributed metadata belongs behind the
//! existing Resource Authority port, not a second concurrent writer.
pub mod plugins;
pub mod server;
pub mod worker;

use axum::{Json, http::StatusCode, response::IntoResponse};
use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

pub const MAX_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_WIRE_BYTES: usize = 12 * 1024 * 1024;
pub const MAX_RESOURCES: usize = 4096;
pub const MAX_RECEIPTS: usize = 2048;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Error {
    pub code: String,
    pub retryable: bool,
    #[serde(skip)]
    pub status: u16,
}
impl Error {
    pub fn new(status: u16, code: &str) -> Self {
        Self {
            code: code.into(),
            retryable: matches!(status, 429 | 503 | 504),
            status,
        }
    }
    pub fn invalid() -> Self {
        Self::new(400, "INVALID_ARGUMENT")
    }
    pub fn invalid_document() -> Self {
        Self::new(422, "INVALID_DOCUMENT")
    }
    pub fn internal() -> Self {
        Self::new(500, "INTERNAL_ERROR")
    }
    pub fn not_found() -> Self {
        Self::new(404, "RESOURCE_NOT_FOUND")
    }
    pub fn unavailable() -> Self {
        Self::new(503, "CAPABILITY_UNAVAILABLE")
    }
}
impl IntoResponse for Error {
    fn into_response(self) -> axum::response::Response {
        (
            StatusCode::from_u16(self.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR),
            Json(json!({"error": self})),
        )
            .into_response()
    }
}

pub fn digest(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}
pub fn random_id() -> Result<String, Error> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).map_err(|_| Error::internal())?;
    Ok(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
}
pub fn safe_name(value: &str, max: usize) -> bool {
    !value.is_empty()
        && value.len() <= max
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
        && value != "."
        && value != ".."
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TenantConfig {
    pub tenant_id: String,
    pub token: String,
    pub workspace_ids: Vec<String>,
    pub permissions: Vec<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Config {
    pub listen: String,
    pub data_dir: PathBuf,
    pub admin_token: String,
    #[serde(default)]
    pub lease_issuer_token: Option<String>,
    pub tenants: Vec<TenantConfig>,
    #[serde(default = "one")]
    pub worker_concurrency: usize,
    #[serde(default = "queue_limit")]
    pub queue_limit: usize,
}
fn one() -> usize {
    1
}
fn queue_limit() -> usize {
    16
}
impl Config {
    pub fn validate(&self) -> Result<(), Error> {
        if self.admin_token.len() < 32
            || !(1..=8).contains(&self.worker_concurrency)
            || self.queue_limit > 128
            || (self.tenants.is_empty() && self.lease_issuer_token.is_none())
        {
            return Err(Error::invalid());
        }
        let mut tokens = std::collections::BTreeSet::new();
        let mut tenants = std::collections::BTreeSet::new();
        tokens.insert(self.admin_token.clone());
        if let Some(token) = &self.lease_issuer_token {
            if token.len() < 32 || !tokens.insert(token.clone()) {
                return Err(Error::invalid());
            }
        }
        for tenant in &self.tenants {
            if !safe_name(&tenant.tenant_id, 64)
                || tenant.token.len() < 32
                || !tokens.insert(tenant.token.clone())
                || !tenants.insert(tenant.tenant_id.clone())
                || tenant.workspace_ids.is_empty()
                || tenant.workspace_ids.iter().any(|w| !safe_name(w, 64))
            {
                return Err(Error::invalid());
            }
        }
        Ok(())
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Resource {
    pub resource_ref: String,
    pub tenant_id: String,
    pub workspace_id: String,
    pub media_type: String,
    pub revision: String,
    pub size: usize,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Receipt {
    pub fingerprint: String,
    pub response: serde_json::Value,
}
#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Catalog {
    pub resources: BTreeMap<String, Resource>,
    pub receipts: BTreeMap<String, Receipt>,
    #[serde(default)]
    pub disabled_plugins: std::collections::BTreeSet<String>,
}
pub struct Store {
    root: PathBuf,
    pub catalog: Catalog,
    // Exclusive directory lock prevents a second filesystem authority writer.
    lock_file: std::fs::File,
}
impl Store {
    pub fn open(root: &Path) -> Result<Self, Error> {
        fs::create_dir_all(root).map_err(|_| Error::internal())?;
        if fs::symlink_metadata(root)
            .map_err(|_| Error::internal())?
            .file_type()
            .is_symlink()
        {
            return Err(Error::invalid());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(root, fs::Permissions::from_mode(0o700))
                .map_err(|_| Error::internal())?;
        }
        let lock_file = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(root.join("authority.lock"))
            .map_err(|_| Error::internal())?;
        #[cfg(unix)]
        {
            use std::os::fd::AsRawFd;
            // SAFETY: flock operates on the open file descriptor, which lives in Store.
            if unsafe { libc::flock(lock_file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
                return Err(Error::new(503, "AUTHORITY_ALREADY_RUNNING"));
            }
        }
        let index = root.join("catalog.json");
        let catalog = if index.exists() {
            if fs::metadata(&index).map_err(|_| Error::internal())?.len() > 32 * 1024 * 1024 {
                return Err(Error::internal());
            }
            serde_json::from_slice(&fs::read(index).map_err(|_| Error::internal())?)
                .map_err(|_| Error::internal())?
        } else {
            Catalog::default()
        };
        Ok(Self {
            root: root.to_path_buf(),
            catalog,
            lock_file,
        })
    }
    pub fn read(&self, resource: &Resource) -> Result<Vec<u8>, Error> {
        let path = self.blob_path(&resource.revision)?;
        let metadata = fs::symlink_metadata(&path).map_err(|_| Error::internal())?;
        if !metadata.is_file() || metadata.len() as usize > MAX_BYTES {
            return Err(Error::internal());
        }
        let bytes = fs::read(path).map_err(|_| Error::internal())?;
        if bytes.len() != resource.size || digest(&bytes) != resource.revision {
            return Err(Error::internal());
        }
        Ok(bytes)
    }
    fn blob_path(&self, hash: &str) -> Result<PathBuf, Error> {
        if hash.len() != 64 || !hash.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(Error::invalid());
        }
        Ok(self.root.join(format!("blob-{hash}")))
    }
    pub fn write_blob(&self, bytes: &[u8]) -> Result<String, Error> {
        if bytes.len() > MAX_BYTES {
            return Err(Error::invalid());
        }
        let hash = digest(bytes);
        let path = self.blob_path(&hash)?;
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        match options.open(&path) {
            Ok(mut file) => {
                file.write_all(bytes)
                    .and_then(|_| file.sync_all())
                    .map_err(|_| Error::internal())?;
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                let metadata = fs::symlink_metadata(&path).map_err(|_| Error::internal())?;
                if !metadata.is_file()
                    || metadata.len() as usize != bytes.len()
                    || digest(&fs::read(&path).map_err(|_| Error::internal())?) != hash
                {
                    return Err(Error::internal());
                }
            }
            Err(_) => return Err(Error::internal()),
        }
        Ok(hash)
    }
    pub fn commit(&mut self, next: Catalog) -> Result<(), Error> {
        if next.resources.len() > MAX_RESOURCES || next.receipts.len() > MAX_RECEIPTS {
            return Err(Error::new(429, "CATALOG_CAPACITY_EXCEEDED"));
        }
        let bytes = serde_json::to_vec(&next).map_err(|_| Error::internal())?;
        let temporary = self.root.join(format!("catalog-{}.tmp", random_id()?));
        let mut file = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&temporary)
            .map_err(|_| Error::internal())?;
        let result = (|| {
            file.write_all(&bytes)
                .and_then(|_| file.sync_all())
                .map_err(|_| Error::internal())?;
            fs::rename(&temporary, self.root.join("catalog.json"))
                .map_err(|_| Error::internal())?;
            fs::File::open(&self.root)
                .and_then(|directory| directory.sync_all())
                .map_err(|_| Error::internal())?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(temporary);
        }
        result?;
        self.catalog = next;
        Ok(())
    }
    pub fn audit(&self, event: &serde_json::Value) -> Result<(), Error> {
        // Metadata only. Two bounded files; export to regional audit storage in production.
        let path = self.root.join("audit.jsonl");
        if fs::metadata(&path).is_ok_and(|m| m.len() > 1024 * 1024) {
            fs::rename(&path, self.root.join("audit.previous.jsonl"))
                .map_err(|_| Error::internal())?;
        }
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .map_err(|_| Error::internal())?;
        writeln!(file, "{}", event).map_err(|_| Error::internal())
    }
}
impl Drop for Store {
    fn drop(&mut self) {
        #[cfg(unix)]
        {
            use std::os::fd::AsRawFd;
            // SAFETY: the lock descriptor remains open until after this drop body.
            unsafe {
                libc::flock(self.lock_file.as_raw_fd(), libc::LOCK_UN);
            }
        }
    }
}
