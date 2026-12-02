use openmuse_shared_runtime::{Config, Error, server, worker};

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() {
    if std::env::args().nth(1).as_deref() == Some("--worker") {
        if let Err(error) = worker::worker_main() {
            eprintln!("{}", serde_json::to_string(&error).unwrap());
            std::process::exit(1);
        }
        return;
    }
    if let Err(error) = serve().await {
        eprintln!("{}", serde_json::to_string(&error).unwrap());
        std::process::exit(1);
    }
}
async fn serve() -> Result<(), Error> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 3 || args[1] != "--config" {
        return Err(Error::invalid());
    }
    let bytes = std::fs::read(&args[2]).map_err(|_| Error::invalid())?;
    if bytes.len() > 1024 * 1024 {
        return Err(Error::invalid());
    }
    let config: Config = serde_json::from_slice(&bytes).map_err(|_| Error::invalid())?;
    let service = server::Service::new(&config)?;
    let listener = tokio::net::TcpListener::bind(&config.listen)
        .await
        .map_err(|_| Error::internal())?;
    println!(
        "{}",
        serde_json::json!({"event":"ready","service":"openmuse-shared-runtime","version":"1.0.4","address":listener.local_addr().map_err(|_|Error::internal())?.to_string()})
    );
    axum::serve(listener, server::router(service.clone()))
        .with_graceful_shutdown(async move {
            #[cfg(unix)]
            {
                let mut terminate =
                    tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
                        .expect("signal handler");
                tokio::select! { _=tokio::signal::ctrl_c()=>{}, _=terminate.recv()=>{} }
            }
            #[cfg(not(unix))]
            let _ = tokio::signal::ctrl_c().await;
            service.cancel_all();
        })
        .await
        .map_err(|_| Error::internal())
}
