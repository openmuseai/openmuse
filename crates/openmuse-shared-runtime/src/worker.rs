use crate::{
    Error, MAX_BYTES, MAX_WIRE_BYTES,
    plugins::{PluginResult, builtin_plugins},
};
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::io::Read;
use std::time::Duration;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::Command,
    sync::watch,
};

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Job {
    pub plugin_id: String,
    pub method: String,
    pub input_base64: String,
    pub arguments: Value,
}

pub fn worker_main() -> Result<(), Error> {
    let mut bytes = Vec::new();
    std::io::stdin()
        .take((MAX_WIRE_BYTES + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| Error::internal())?;
    if bytes.len() > MAX_WIRE_BYTES {
        return Err(Error::invalid());
    }
    let job: Job = serde_json::from_slice(&bytes).map_err(|_| Error::invalid())?;
    let input = base64::engine::general_purpose::STANDARD
        .decode(job.input_base64)
        .map_err(|_| Error::invalid())?;
    if input.len() > MAX_BYTES {
        return Err(Error::invalid());
    }
    let registry = builtin_plugins();
    let plugin = registry
        .get(&job.plugin_id)
        .ok_or_else(Error::unavailable)?;
    let output = plugin.execute(&job.method, &input, job.arguments)?;
    let wire = serde_json::to_vec(&output).map_err(|_| Error::internal())?;
    if wire.len() > MAX_WIRE_BYTES {
        return Err(Error::invalid());
    }
    println!(
        "{}",
        String::from_utf8(wire).map_err(|_| Error::internal())?
    );
    Ok(())
}

pub async fn execute(
    job: Job,
    timeout: Duration,
    mut cancelled: watch::Receiver<bool>,
) -> Result<PluginResult, Error> {
    if *cancelled.borrow() {
        return Err(Error::new(409, "CANCELLED"));
    }
    let executable = std::env::current_exe().map_err(|_| Error::internal())?;
    let mut command = Command::new(executable);
    command
        .arg("--worker")
        .env_clear()
        .env("LANG", "C.UTF-8")
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .kill_on_drop(true);
    #[cfg(unix)]
    {
        command.process_group(0);
    }
    let mut child = command.spawn().map_err(|_| Error::internal())?;
    let pid = child.id().ok_or_else(Error::internal)?;
    let input = serde_json::to_vec(&job).map_err(|_| Error::internal())?;
    let mut stdin = child.stdin.take().ok_or_else(Error::internal)?;
    let stdout = child.stdout.take().ok_or_else(Error::internal)?;
    let stderr = child.stderr.take().ok_or_else(Error::internal)?;
    let output_task = tokio::spawn(async move {
        let mut bytes = Vec::new();
        stdout
            .take((MAX_WIRE_BYTES + 1) as u64)
            .read_to_end(&mut bytes)
            .await
            .map(|_| bytes)
    });
    let error_task = tokio::spawn(async move {
        let mut bytes = Vec::new();
        stderr
            .take(4097)
            .read_to_end(&mut bytes)
            .await
            .map(|_| bytes)
    });
    let execution = async {
        stdin
            .write_all(&input)
            .await
            .map_err(|_| Error::internal())?;
        drop(stdin);
        let status = child.wait().await.map_err(|_| Error::internal())?;
        Ok::<_, Error>(status)
    };
    let result = tokio::select! {
        value=execution=>value,
        _=tokio::time::sleep(timeout)=>Err(Error::new(504,"DEADLINE_EXCEEDED")),
        _=cancelled.changed()=>Err(Error::new(409,"CANCELLED")),
    };
    if result.is_err() {
        #[cfg(unix)]
        {
            // SAFETY: each child starts a fresh process group with its own pid.
            unsafe {
                libc::kill(-(pid as i32), libc::SIGKILL);
            }
        }
        let _ = child.kill().await;
        let _ = child.wait().await;
    }
    let output = output_task
        .await
        .map_err(|_| Error::internal())?
        .map_err(|_| Error::internal())?;
    let error = error_task
        .await
        .map_err(|_| Error::internal())?
        .map_err(|_| Error::internal())?;
    let status = result?;
    if !status.success() {
        let mut reported: Error =
            serde_json::from_slice(&error).unwrap_or_else(|_| Error::internal());
        reported.status = match reported.code.as_str() {
            "INVALID_DOCUMENT" => 422,
            "INVALID_ARGUMENT" => 400,
            "CAPABILITY_UNAVAILABLE" => 503,
            _ => 500,
        };
        return Err(reported);
    }
    if output.len() > MAX_WIRE_BYTES {
        return Err(Error::invalid());
    }
    serde_json::from_slice(&output).map_err(|_| Error::internal())
}
