use axum::{
    extract::DefaultBodyLimit,
    http::{HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    routing::get,
    Json, Router,
};
use serde::Serialize;
use std::{
    collections::BTreeMap,
    env,
    net::SocketAddr,
};
use tracing_subscriber::EnvFilter;

// ---------- Types ----------

#[derive(Serialize)]
struct Health { status: &'static str }

// (No top-level info payload; root serves env vars.)

// No custom error type needed; handlers respond directly.

// ---------- Security helpers ----------

fn apply_security_headers(resp: &mut Response) {
    let headers = resp.headers_mut();
    // Conservative defaults; these are safe for most JSON APIs
    headers.insert(
        HeaderName::from_static("x-content-type-options"),
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(
        HeaderName::from_static("x-frame-options"),
        HeaderValue::from_static("DENY"),
    );
    // HTTP-only service: intentionally omit HSTS as it is HTTPS-only.
    // Content-Security-Policy is largely irrelevant for APIs, but add a minimal default
    headers.insert(
        HeaderName::from_static("content-security-policy"),
        HeaderValue::from_static("default-src 'none'"),
    );
}

// Re-define HeaderName locally to avoid importing the entire module name repeatedly
use axum::http::HeaderName;

// (No auth required: endpoint is anonymously accessible by design.)

fn redact_value(key: &str, value: &str) -> String {
    let k = key.to_ascii_lowercase();
    let sensitive_markers = [
        "secret", "password", "passwd", "token", "key", "private", "credential", "cookie", "auth",
    ];
    if sensitive_markers.iter().any(|m| k.contains(m)) {
        "***".to_string()
    } else {
        value.to_string()
    }
}

// ---------- Handlers ----------

async fn health_handler() -> impl IntoResponse {
    let body = Json(Health { status: "ok" });
    let mut resp = (StatusCode::OK, body).into_response();
    apply_security_headers(&mut resp);
    resp
}

// (Root handler not needed; env handler serves at "/".)

async fn env_handler() -> impl IntoResponse {
    let mut map: BTreeMap<String, String> = BTreeMap::new();
    // Optional allow-prefix filtering: ENV_EXPOSE_ALLOW_PREFIXES="APP_,SERVICE_"
    let allow_prefixes = env::var("ENV_EXPOSE_ALLOW_PREFIXES").ok().map(|v| {
        v.split(',')
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
    });

    for (k, v) in env::vars() {
        if let Some(prefixes) = &allow_prefixes {
            if !prefixes.iter().any(|p| k.starts_with(p)) {
                continue;
            }
        }
        map.insert(k.clone(), redact_value(&k, &v));
    }

    let body = Json(map);
    let mut resp = (StatusCode::OK, body).into_response();
    apply_security_headers(&mut resp);
    resp
}

// ---------- Shutdown handling ----------

async fn shutdown_signal() {
    // SIGINT (Ctrl+C)
    let ctrl_c = async {
        #[cfg(unix)]
        {
            use tokio::signal::unix::{signal, SignalKind};
            let mut term = signal(SignalKind::terminate()).expect("install SIGTERM handler");
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {},
                _ = term.recv() => {},
            }
        }
        #[cfg(not(unix))]
        {
            tokio::signal::ctrl_c()
                .await
                .expect("install Ctrl+C handler");
        }
    };

    ctrl_c.await;
    tracing::info!("shutdown signal received");
}

// ---------- Main ----------

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Logging: default to info if RUST_LOG not set.
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    tracing_subscriber::fmt().with_env_filter(filter).init();

    // Routes
    let app = Router::new()
        .route("/", get(env_handler))
        .route("/healthz", get(health_handler))
        .route("/env", get(env_handler))
        .layer(DefaultBodyLimit::max(1024 * 1024)); // 1MiB max body

    // Binding configuration: BIND_ADDR overrides PORT/HOST
    let addr: SocketAddr = match env::var("BIND_ADDR") {
        Ok(addr_str) => addr_str.parse().map_err(|e| {
            format!("invalid BIND_ADDR '{}': {}", addr_str, e)
        })?,
        Err(_) => {
            let host = env::var("HOST").unwrap_or_else(|_| "0.0.0.0".into());
            let port: u16 = env::var("PORT")
                .ok()
                .and_then(|s| s.parse().ok())
                .unwrap_or(8080);
            format!("{}:{}", host, port).parse().expect("valid host:port")
        }
    };

    let listener = tokio::net::TcpListener::bind(addr).await?;
    tracing::info!("listening on {}", addr);
    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;
    Ok(())
}
