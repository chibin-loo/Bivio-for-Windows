//! The local bridge for AI assistants (MCP/server.mjs), as on macOS (Sources/AgentBridge.swift):
//! one newline-ended JSON request per connection, {id, method, params, expires_at}, answered with
//! {id, result} or {id, error: {code, message}}.
//!
//! Windows: a named pipe, \\.\pipe\bivio-agent-<user name>. Remote clients are refused, the pipe
//! is created as the first instance (nothing else can squat on the name), and its default access
//! list lets only this user (and administrators and the system) write to it; app containers,
//! such as Bivio's own build sandbox, can't open it. Elsewhere (development): a Unix socket in a
//! folder only this user can open.
//!
//! The window carries out each request (it holds the live editor), so a request goes to it as an
//! event and its answer comes back through `agent_reply`.

use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::oneshot;

/// Sources/Tuning.swift: Agents.
const MAX_REQUEST_BYTES: usize = 4 << 20;
const REQUEST_READ_TIMEOUT: Duration = Duration::from_secs(10);
const REPLY_WAIT: Duration = Duration::from_secs(185);

#[derive(Default)]
pub struct Pending {
    next: AtomicU64,
    waiting: Mutex<HashMap<u64, oneshot::Sender<Value>>>,
}

#[derive(Deserialize)]
struct Request {
    id: String,
    method: String,
    params: Value,
    #[serde(default)]
    expires_at: f64,
}

pub fn address() -> String {
    if let Ok(a) = std::env::var("BIVIO_AGENT_SOCKET") {
        return a;
    }
    #[cfg(windows)]
    {
        let user = std::env::var("USERNAME").unwrap_or_else(|_| "user".into());
        format!(r"\\.\pipe\bivio-agent-{user}")
    }
    #[cfg(not(windows))]
    {
        let base = std::env::var_os("XDG_RUNTIME_DIR").map(std::path::PathBuf::from).unwrap_or_else(|| std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/share/bivio"));
        base.join("bivio-agent.sock").to_string_lossy().into_owned()
    }
}

fn error(id: &str, code: &str, message: &str) -> Value {
    json!({"id": id, "error": {"code": code, "message": message}})
}

async fn serve<S: AsyncRead + AsyncWrite + Unpin>(app: AppHandle, stream: S) {
    let (read, mut write) = tokio::io::split(stream);
    let mut reader = BufReader::new(read.take(MAX_REQUEST_BYTES as u64 + 1));
    let mut line = Vec::new();
    let got = tokio::time::timeout(REQUEST_READ_TIMEOUT, reader.read_until(b'\n', &mut line)).await;
    let reply = match got {
        Ok(Ok(_)) if line.ends_with(b"\n") && line.len() <= MAX_REQUEST_BYTES => match serde_json::from_slice::<Request>(&line[..line.len() - 1]) {
            Ok(req) => handle(&app, req).await,
            Err(_) => error("", "INVALID_REQUEST", "Expected one newline-delimited JSON request (maximum 4 MiB)"),
        },
        _ => error("", "INVALID_REQUEST", "Expected one newline-delimited JSON request (maximum 4 MiB)"),
    };
    let mut bytes = serde_json::to_vec(&reply).unwrap_or_default();
    bytes.push(b'\n');
    let _ = tokio::time::timeout(Duration::from_secs(30), write.write_all(&bytes)).await;
    let _ = write.shutdown().await;
}

async fn handle(app: &AppHandle, req: Request) -> Value {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs_f64();
    if req.expires_at <= now {
        return error(&req.id, "EXPIRED", "Request expired before execution");
    }
    let pending = app.state::<Pending>();
    let token = pending.next.fetch_add(1, Ordering::SeqCst);
    let (tx, rx) = oneshot::channel();
    pending.waiting.lock().unwrap().insert(token, tx);
    if app.emit("agent-request", json!({"token": token, "method": req.method, "params": req.params})).is_err() {
        pending.waiting.lock().unwrap().remove(&token);
        return error(&req.id, "APP_ERROR", "The Bivio window isn't ready");
    }
    match tokio::time::timeout(REPLY_WAIT, rx).await {
        Ok(Ok(answer)) => {
            if let Some(e) = answer.get("error") {
                json!({"id": req.id, "error": e})
            } else {
                json!({"id": req.id, "result": answer.get("result").cloned().unwrap_or(Value::Null)})
            }
        }
        _ => {
            pending.waiting.lock().unwrap().remove(&token);
            error(&req.id, "TIMEOUT", "Bivio did not finish the request in time. Inspect get_state before retrying a write.")
        }
    }
}

/// The window's answer to a request: {result} or {error: {code, message}}.
#[tauri::command]
pub fn agent_reply(pending: tauri::State<Pending>, token: u64, answer: Value) {
    if let Some(tx) = pending.waiting.lock().unwrap().remove(&token) {
        let _ = tx.send(answer);
    }
}

/// Where the bridge listens, for the window's About text and for tests.
#[tauri::command]
pub fn agent_address() -> String {
    address()
}

pub fn start(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        if let Err(e) = listen(app).await {
            eprintln!("Bivio's assistant bridge didn't start: {e}");
        }
    });
}

#[cfg(windows)]
async fn listen(app: AppHandle) -> std::io::Result<()> {
    use tokio::net::windows::named_pipe::ServerOptions;
    let name = address();
    let mut server = ServerOptions::new().first_pipe_instance(true).reject_remote_clients(true).create(&name)?;
    loop {
        // A client that went away again before it was let in is an error here; it must not end the
        // bridge for everyone after it.
        let connected = server.connect().await.is_ok();
        let next = loop {
            match ServerOptions::new().reject_remote_clients(true).create(&name) {
                Ok(next) => break next,
                Err(_) => tokio::time::sleep(Duration::from_millis(200)).await,
            }
        };
        let client = std::mem::replace(&mut server, next);
        if connected {
            tauri::async_runtime::spawn(serve(app.clone(), client));
        } else {
            drop(client);
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }
}

#[cfg(unix)]
async fn listen(app: AppHandle) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let path = std::path::PathBuf::from(address());
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
        if std::env::var_os("XDG_RUNTIME_DIR").is_none() || std::env::var("BIVIO_AGENT_SOCKET").is_ok() {
            std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
        }
    }
    // A socket left behind by an earlier run that no one answers on any more.
    if path.exists() && tokio::net::UnixStream::connect(&path).await.is_err() {
        std::fs::remove_file(&path)?;
    }
    let listener = tokio::net::UnixListener::bind(&path)?;
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
    loop {
        let (stream, _) = listener.accept().await?;
        // Only this user's own processes.
        if stream.peer_cred().map(|c| c.uid() != unsafe { libc_getuid() }).unwrap_or(true) {
            continue;
        }
        let app = app.clone();
        tauri::async_runtime::spawn(serve(app, stream));
    }
}

#[cfg(unix)]
unsafe fn libc_getuid() -> u32 {
    extern "C" {
        fn getuid() -> u32;
    }
    getuid()
}
