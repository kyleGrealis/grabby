#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use chrono::Local;
use serde::Serialize;
use std::env;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::SystemTime;
use tauri::{Manager, State, Window};

#[derive(Clone, Serialize)]
struct InitialPayload {
    data_url: String,
    path: Option<String>,
}

#[derive(Serialize)]
struct RecentCapture {
    path: String,
    name: String,
    data_url: String,
}

struct AppState {
    initial: Mutex<Option<InitialPayload>>,
}

fn save_dir() -> PathBuf {
    let base = dirs::picture_dir()
        .or_else(|| dirs::home_dir().map(|h| h.join("Pictures")))
        .unwrap_or_else(|| PathBuf::from("."));
    let dir = base.join("Grabby");
    let _ = fs::create_dir_all(&dir);
    dir
}

fn next_capture_path() -> PathBuf {
    let dir = save_dir();
    let stamp = Local::now().format("%Y-%m-%d_%H-%M-%S").to_string();
    let base = format!("Grabby_{}", stamp);
    let mut candidate = dir.join(format!("{}.png", base));
    let mut counter = 2;
    while candidate.exists() {
        candidate = dir.join(format!("{}_{}.png", base, counter));
        counter += 1;
    }
    candidate
}

fn sorted_recent_paths(limit: usize) -> Vec<PathBuf> {
    let dir = save_dir();
    let Ok(entries) = fs::read_dir(&dir) else {
        return Vec::new();
    };
    let mut files: Vec<(PathBuf, SystemTime)> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_file()
                && p.extension()
                    .and_then(|e| e.to_str())
                    .map(|e| e.eq_ignore_ascii_case("png"))
                    .unwrap_or(false)
        })
        .map(|p| {
            let mtime = p
                .metadata()
                .and_then(|m| m.modified())
                .unwrap_or(SystemTime::UNIX_EPOCH);
            (p, mtime)
        })
        .collect();
    files.sort_by(|a, b| b.1.cmp(&a.1));
    files.into_iter().take(limit).map(|(p, _)| p).collect()
}

fn bytes_to_data_url(bytes: &[u8]) -> String {
    format!("data:image/png;base64,{}", B64.encode(bytes))
}

fn decode_data_url(data_url: &str) -> Result<Vec<u8>, String> {
    let raw = data_url
        .strip_prefix("data:image/png;base64,")
        .unwrap_or(data_url);
    B64.decode(raw).map_err(|e| format!("base64 decode failed: {}", e))
}

fn run_wayland_capture(fullscreen: bool) -> Result<Option<Vec<u8>>, String> {
    if fullscreen {
        let out = Command::new("grim")
            .arg("-")
            .output()
            .map_err(|e| format!("Failed to run grim: {}", e))?;
        if !out.status.success() || out.stdout.is_empty() {
            return Ok(None);
        }
        return Ok(Some(out.stdout));
    }

    let sel = Command::new("slurp")
        .output()
        .map_err(|e| format!("Failed to run slurp: {}", e))?;
    if !sel.status.success() {
        return Ok(None);
    }
    let geom = String::from_utf8_lossy(&sel.stdout).trim().to_string();
    if geom.is_empty() {
        return Ok(None);
    }

    let out = Command::new("grim")
        .args(["-g", &geom, "-"])
        .output()
        .map_err(|e| format!("Failed to run grim: {}", e))?;
    if !out.status.success() || out.stdout.is_empty() {
        return Ok(None);
    }
    Ok(Some(out.stdout))
}

fn resolve_initial_capture() -> Result<Option<InitialPayload>, String> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.iter().any(|a| a == "--full") {
        let Some(bytes) = run_wayland_capture(true)? else {
            return Ok(None);
        };
        return Ok(Some(InitialPayload {
            data_url: bytes_to_data_url(&bytes),
            path: None,
        }));
    }

    if args.iter().any(|a| a == "--latest") {
        if let Some(latest) = sorted_recent_paths(1).into_iter().next() {
            let bytes = fs::read(&latest).map_err(|e| e.to_string())?;
            return Ok(Some(InitialPayload {
                data_url: bytes_to_data_url(&bytes),
                path: Some(latest.to_string_lossy().to_string()),
            }));
        }
    }

    if let Some(file_arg) = args.iter().find(|a| !a.starts_with('-')) {
        let p = Path::new(file_arg);
        let bytes = fs::read(p).map_err(|e| format!("Failed to read {}: {}", file_arg, e))?;
        return Ok(Some(InitialPayload {
            data_url: bytes_to_data_url(&bytes),
            path: Some(p.canonicalize().unwrap_or_else(|_| p.to_path_buf()).to_string_lossy().to_string()),
        }));
    }

    let Some(bytes) = run_wayland_capture(false)? else {
        return Ok(None);
    };
    Ok(Some(InitialPayload {
        data_url: bytes_to_data_url(&bytes),
        path: None,
    }))
}

#[tauri::command]
fn get_initial_image(state: State<'_, AppState>) -> Option<InitialPayload> {
    state.initial.lock().ok().and_then(|g| g.clone())
}

#[tauri::command]
fn capture_region(window: Window, fullscreen: bool) -> Result<Option<String>, String> {
    let _ = window.hide();
    std::thread::sleep(std::time::Duration::from_millis(160));
    let res = run_wayland_capture(fullscreen);
    let _ = window.show();
    let _ = window.set_focus();
    match res? {
        Some(bytes) => Ok(Some(bytes_to_data_url(&bytes))),
        None => Ok(None),
    }
}

#[tauri::command]
fn save_png(png_base64: String, existing_path: Option<String>) -> Result<String, String> {
    let bytes = decode_data_url(&png_base64)?;
    let target = existing_path
        .map(PathBuf::from)
        .unwrap_or_else(next_capture_path);
    if let Some(parent) = target.parent() {
        let _ = fs::create_dir_all(parent);
    }
    fs::write(&target, bytes).map_err(|e| format!("Failed to save PNG: {}", e))?;
    Ok(target.to_string_lossy().to_string())
}

#[tauri::command]
fn copy_png(png_base64: String) -> Result<(), String> {
    let bytes = decode_data_url(&png_base64)?;
    if let Ok(mut child) = Command::new("wl-copy")
        .args(["--type", "image/png"])
        .stdin(Stdio::piped())
        .spawn()
    {
        if let Some(stdin) = child.stdin.as_mut() {
            stdin.write_all(&bytes).map_err(|e| e.to_string())?;
        }
        let status = child.wait().map_err(|e| e.to_string())?;
        if status.success() {
            return Ok(());
        }
    }
    let mut child = Command::new("xclip")
        .args(["-selection", "clipboard", "-t", "image/png", "-i"])
        .stdin(Stdio::piped())
        .spawn()
        .map_err(|e| format!("Clipboard failed (install wl-clipboard): {}", e))?;
    if let Some(stdin) = child.stdin.as_mut() {
        stdin.write_all(&bytes).map_err(|e| e.to_string())?;
    }
    child.wait().map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
fn list_recent_captures(limit: usize) -> Vec<RecentCapture> {
    sorted_recent_paths(limit)
        .into_iter()
        .filter_map(|p| {
            let bytes = fs::read(&p).ok()?;
            let name = p.file_name()?.to_string_lossy().to_string();
            Some(RecentCapture {
                path: p.to_string_lossy().to_string(),
                name,
                data_url: bytes_to_data_url(&bytes),
            })
        })
        .collect()
}

#[tauri::command]
fn load_image_file(path: String) -> Result<String, String> {
    let bytes = fs::read(&path).map_err(|e| format!("Failed to read {}: {}", path, e))?;
    Ok(bytes_to_data_url(&bytes))
}

fn main() {
    let initial = match resolve_initial_capture() {
        Ok(Some(payload)) => payload,
        Ok(None) => return, // User cancelled slurp
        Err(err) => {
            eprintln!("grabby: {}", err);
            std::process::exit(1);
        }
    };

    tauri::Builder::default()
        .manage(AppState {
            initial: Mutex::new(Some(initial)),
        })
        .setup(|app| {
            if let Some(win) = app.get_webview_window("main") {
                let _ = win.set_focus();
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_initial_image,
            capture_region,
            save_png,
            copy_png,
            list_recent_captures,
            load_image_file
        ])
        .run(tauri::generate_context!())
        .expect("error while running Grabby");
}
