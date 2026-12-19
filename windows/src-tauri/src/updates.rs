//! Updating the app from its GitHub releases. The update's installer must carry a signature made
//! with the release key, for exactly the version announced (`requireSignedVersion`), so neither
//! GitHub nor the network can hand out anything else. Checking sends nothing about the user or
//! their documents; nothing is downloaded or installed without a click.
//!
//! Builds without the release key's public half (`plugins.updater.pubkey` in tauri.conf.json)
//! don't update themselves.

use serde::Serialize;
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Emitter, State};
use tauri_plugin_updater::{Update, UpdaterExt};

/// The update the last check found, and its installer once downloaded.
#[derive(Default)]
pub struct Found(Mutex<Option<(Update, Option<Vec<u8>>)>>);

#[derive(Serialize)]
pub struct Check {
    /// The version running now.
    version: String,
    /// Whether this build can update itself.
    enabled: bool,
    available: Option<Available>,
}

#[derive(Serialize)]
pub struct Available {
    version: String,
    notes: String,
}

fn enabled(app: &AppHandle) -> bool {
    let key = app.config().plugins.0.get("updater").and_then(|u| u.get("pubkey")).and_then(|k| k.as_str());
    cfg!(windows) && key.map(|k| !k.is_empty()).unwrap_or(false)
}

#[tauri::command]
pub fn app_version(app: AppHandle) -> Check {
    Check { version: app.package_info().version.to_string(), enabled: enabled(&app), available: None }
}

#[tauri::command]
pub async fn check_for_update(app: AppHandle, found: State<'_, Found>) -> Result<Check, String> {
    let mut check = app_version(app.clone());
    if !check.enabled {
        return Ok(check);
    }
    let e = |e: tauri_plugin_updater::Error| format!("Couldn't check for updates: {e}");
    let update = app.updater_builder().timeout(Duration::from_secs(30)).build().map_err(e)?.check().await.map_err(e)?;
    check.available = update.as_ref().map(|u| Available { version: u.version.clone(), notes: u.body.clone().unwrap_or_default() });
    *found.0.lock().unwrap() = update.map(|mut u| {
        // The check's time limit would also cut off the download, which is much larger.
        u.timeout = Some(Duration::from_secs(30 * 60));
        (u, None)
    });
    Ok(check)
}

/// Downloads the update the last check found and checks its signature. Progress goes to the
/// window as "update-progress", in percent.
#[tauri::command]
pub async fn download_update(app: AppHandle, found: State<'_, Found>) -> Result<(), String> {
    let update = found.0.lock().unwrap().as_ref().map(|(u, _)| u.clone()).ok_or("Check for updates first.")?;
    let (mut received, mut shown) = (0u64, u64::MAX);
    let bytes = update
        .download(
            |chunk, total| {
                received += chunk as u64;
                let percent = total.filter(|t| *t > 0).map(|t| (received * 100 / t).min(100)).unwrap_or(0);
                if percent != shown {
                    shown = percent;
                    let _ = app.emit("update-progress", percent);
                }
            },
            || {},
        )
        .await
        .map_err(|e| format!("The update couldn't be downloaded: {e}"))?;
    *found.0.lock().unwrap() = Some((update, Some(bytes)));
    Ok(())
}

/// Starts the downloaded installer and quits; the installer opens the new version. Returns only
/// if it couldn't start. The window has saved the user's edits by now.
#[tauri::command]
pub async fn install_update(found: State<'_, Found>) -> Result<(), String> {
    let Some((update, Some(bytes))) = found.0.lock().unwrap().clone() else {
        return Err("Download the update first.".into());
    };
    tauri::async_runtime::spawn_blocking(move || update.install(bytes))
        .await
        .map_err(|e| e.to_string())?
        .map_err(|e| format!("The update's installer couldn't start: {e}"))
}
