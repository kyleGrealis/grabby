#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use chrono::Local;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::env;
use std::fs;
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::SystemTime;
use tauri::{Emitter, Manager, State, Window};

#[derive(Clone, Serialize, Deserialize)]
struct InitialPayload {
    data_url: Option<String>,
    path: Option<String>,
    auto_record: bool,
    recorded_path: Option<String>,
}

#[derive(Serialize)]
struct RecentCapture {
    path: String,
    name: String,
    ext: String,
    data_url: Option<String>,
}

#[derive(Serialize)]
struct AudioSource {
    name: String,
    label: String,
}

#[derive(Clone, Serialize, Deserialize)]
struct GrabbyPrefs {
    #[serde(default = "default_true")]
    include_cursor: bool,
    #[serde(default = "default_true")]
    record_audio: bool,
    #[serde(default)]
    audio_source: Option<String>,
    #[serde(default)]
    save_dir: Option<String>,
    #[serde(default = "default_theme")]
    theme: String,
    #[serde(default = "default_format")]
    recording_format: String,
    #[serde(default)]
    dismissed_recents: Vec<String>,
}

fn default_true() -> bool {
    true
}

fn default_theme() -> String {
    "dark".to_string()
}

fn default_format() -> String {
    "mp4".to_string()
}

impl Default for GrabbyPrefs {
    fn default() -> Self {
        Self {
            include_cursor: true,
            record_audio: true,
            audio_source: None,
            save_dir: None,
            theme: default_theme(),
            recording_format: default_format(),
            dismissed_recents: Vec::new(),
        }
    }
}

struct ActiveRecording {
    child: Child,
    temp_mp4: PathBuf,
}

#[derive(Serialize, Deserialize)]
struct CliRecordingState {
    pid: u32,
    temp_mp4: String,
    format: String,
}

struct AppState {
    initial: Mutex<Option<InitialPayload>>,
    recording: Mutex<Option<ActiveRecording>>,
}

fn config_path() -> PathBuf {
    let base = dirs::config_dir()
        .or_else(|| dirs::home_dir().map(|h| h.join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    let dir = base.join("grabby");
    let _ = fs::create_dir_all(&dir);
    dir.join("prefs.json")
}

fn load_prefs() -> GrabbyPrefs {
    let path = config_path();
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn save_prefs(prefs: &GrabbyPrefs) {
    let path = config_path();
    if let Ok(json) = serde_json::to_string_pretty(prefs) {
        let _ = fs::write(path, json);
    }
}

fn save_dir() -> PathBuf {
    let prefs = load_prefs();
    if let Some(custom) = prefs.save_dir {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            let expanded = if let Some(rest) = trimmed.strip_prefix("~/") {
                dirs::home_dir()
                    .map(|h| h.join(rest))
                    .unwrap_or_else(|| PathBuf::from(trimmed))
            } else {
                PathBuf::from(trimmed)
            };
            let _ = fs::create_dir_all(&expanded);
            return expanded;
        }
    }
    let base = dirs::picture_dir()
        .or_else(|| dirs::home_dir().map(|h| h.join("Pictures")))
        .unwrap_or_else(|| PathBuf::from("."));
    let dir = base.join("Grabby");
    let _ = fs::create_dir_all(&dir);
    dir
}

fn next_capture_path(ext: &str) -> PathBuf {
    let dir = save_dir();
    let stamp = Local::now().format("%Y-%m-%d_%H-%M-%S").to_string();
    let base = format!("Grabby_{}", stamp);
    let mut candidate = dir.join(format!("{}.{}", base, ext));
    let mut counter = 2;
    while candidate.exists() {
        candidate = dir.join(format!("{}_{}.{}", base, counter, ext));
        counter += 1;
    }
    candidate
}

fn sorted_recent_paths(limit: usize, include_recordings: bool) -> Vec<PathBuf> {
    let dir = save_dir();
    let Ok(entries) = fs::read_dir(&dir) else {
        return Vec::new();
    };
    let prefs = load_prefs();
    let dismissed: HashSet<String> = prefs.dismissed_recents.into_iter().collect();

    let mut files: Vec<(PathBuf, SystemTime)> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            if !p.is_file() {
                return false;
            }
            if dismissed.contains(&p.to_string_lossy().to_string()) {
                return false;
            }
            let ext = p
                .extension()
                .and_then(|e| e.to_str())
                .map(|e| e.to_ascii_lowercase())
                .unwrap_or_default();
            if include_recordings {
                ext == "png" || ext == "mp4" || ext == "gif"
            } else {
                ext == "png"
            }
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

fn bytes_to_data_url(bytes: &[u8], mime: &str) -> String {
    format!("data:{};base64,{}", mime, B64.encode(bytes))
}

fn decode_data_url(data_url: &str) -> Result<Vec<u8>, String> {
    let raw = data_url
        .strip_prefix("data:image/png;base64,")
        .unwrap_or(data_url);
    B64.decode(raw).map_err(|e| format!("base64 decode failed: {}", e))
}

fn run_slurp(border_hex: &str) -> Result<Option<String>, String> {
    let sel = Command::new("slurp")
        .args(["-c", border_hex, "-b", "#11111b66", "-w", "2", "-d"])
        .output()
        .map_err(|e| format!("Failed to run slurp: {}", e))?;
    if !sel.status.success() {
        return Ok(None);
    }
    let geom = String::from_utf8_lossy(&sel.stdout).trim().to_string();
    if geom.is_empty() {
        return Ok(None);
    }
    Ok(Some(geom))
}

fn run_wayland_capture(fullscreen: bool, include_cursor: bool) -> Result<Option<Vec<u8>>, String> {
    let mut args: Vec<String> = Vec::new();
    if include_cursor {
        args.push("-c".to_string());
    }

    if !fullscreen {
        let Some(geom) = run_slurp("#B496E6ee")? else {
            return Ok(None);
        };
        args.push("-g".to_string());
        args.push(geom);
    }
    args.push("-".to_string());

    let out = Command::new("grim")
        .args(&args)
        .output()
        .map_err(|e| format!("Failed to run grim: {}", e))?;
    if !out.status.success() || out.stdout.is_empty() {
        return Ok(None);
    }
    Ok(Some(out.stdout))
}

fn resolve_initial_capture() -> Result<Option<InitialPayload>, String> {
    let args: Vec<String> = env::args().skip(1).collect();
    let prefs = load_prefs();

    if args.iter().any(|a| a == "--record") {
        let latest = sorted_recent_paths(1, false).into_iter().next();
        let (data_url, path) = if let Some(p) = latest {
            let url = fs::read(&p).ok().map(|b| bytes_to_data_url(&b, "image/png"));
            (url, Some(p.to_string_lossy().to_string()))
        } else {
            (None, None)
        };
        return Ok(Some(InitialPayload {
            data_url,
            path,
            auto_record: true,
            recorded_path: None,
        }));
    }

    if args.iter().any(|a| a == "--full") {
        let Some(bytes) = run_wayland_capture(true, prefs.include_cursor)? else {
            return Ok(None);
        };
        return Ok(Some(InitialPayload {
            data_url: Some(bytes_to_data_url(&bytes, "image/png")),
            path: None,
            auto_record: false,
            recorded_path: None,
        }));
    }

    if args.iter().any(|a| a == "--latest") {
        if let Some(latest) = sorted_recent_paths(1, false).into_iter().next() {
            let bytes = fs::read(&latest).map_err(|e| e.to_string())?;
            return Ok(Some(InitialPayload {
                data_url: Some(bytes_to_data_url(&bytes, "image/png")),
                path: Some(latest.to_string_lossy().to_string()),
                auto_record: false,
                recorded_path: None,
            }));
        }
    }

    if let Some(file_arg) = args.iter().find(|a| !a.starts_with('-')) {
        let p = Path::new(file_arg);
        let bytes = fs::read(p).map_err(|e| format!("Failed to read {}: {}", file_arg, e))?;
        return Ok(Some(InitialPayload {
            data_url: Some(bytes_to_data_url(&bytes, "image/png")),
            path: Some(
                p.canonicalize()
                    .unwrap_or_else(|_| p.to_path_buf())
                    .to_string_lossy()
                    .to_string(),
            ),
            auto_record: false,
            recorded_path: None,
        }));
    }

    let Some(bytes) = run_wayland_capture(false, prefs.include_cursor)? else {
        return Ok(None);
    };
    Ok(Some(InitialPayload {
        data_url: Some(bytes_to_data_url(&bytes, "image/png")),
        path: None,
        auto_record: false,
        recorded_path: None,
    }))
}

#[tauri::command]
fn get_initial_image(state: State<'_, AppState>) -> Option<InitialPayload> {
    state.initial.lock().ok().and_then(|g| g.clone())
}

#[tauri::command]
fn get_prefs() -> GrabbyPrefs {
    load_prefs()
}

#[tauri::command]
fn set_include_cursor(enabled: bool) {
    let mut prefs = load_prefs();
    prefs.include_cursor = enabled;
    save_prefs(&prefs);
}

#[tauri::command]
fn set_record_audio(enabled: bool) {
    let mut prefs = load_prefs();
    prefs.record_audio = enabled;
    save_prefs(&prefs);
}

#[tauri::command]
fn set_audio_source(source: Option<String>) {
    let mut prefs = load_prefs();
    prefs.audio_source = source.filter(|s| !s.trim().is_empty());
    save_prefs(&prefs);
}

/// Enumerate PipeWire/PulseAudio microphone sources (skipping output monitors).
fn list_audio_sources_impl() -> Vec<AudioSource> {
    let out = match Command::new("pactl").args(["list", "sources"]).output() {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout).into_owned(),
        _ => return Vec::new(),
    };

    let mut sources = Vec::new();
    let mut cur_name: Option<String> = None;
    let mut cur_desc: Option<String> = None;

    let flush = |sources: &mut Vec<AudioSource>,
                 name: &mut Option<String>,
                 desc: &mut Option<String>| {
        if let Some(n) = name.take() {
            let d = desc.take();
            if !n.ends_with(".monitor") {
                let label = d.unwrap_or_else(|| n.clone());
                sources.push(AudioSource { name: n, label });
            }
        } else {
            *desc = None;
        }
    };

    for line in out.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("Source #") {
            flush(&mut sources, &mut cur_name, &mut cur_desc);
        } else if let Some(rest) = trimmed.strip_prefix("Name: ") {
            cur_name = Some(rest.trim().to_string());
        } else if let Some(rest) = trimmed.strip_prefix("Description: ") {
            cur_desc = Some(rest.trim().to_string());
        }
    }
    flush(&mut sources, &mut cur_name, &mut cur_desc);
    sources
}

#[tauri::command]
fn list_audio_sources() -> Vec<AudioSource> {
    list_audio_sources_impl()
}

/// Resolve wf-recorder audio args from saved prefs, avoiding monitor sinks.
fn resolve_wf_recorder_audio_args(prefs: &GrabbyPrefs) -> Vec<String> {
    if !prefs.record_audio {
        return Vec::new();
    }
    if let Some(ref src) = prefs.audio_source {
        if !src.trim().is_empty() {
            return vec![format!("--audio={}", src.trim())];
        }
    }
    if let Ok(out) = Command::new("pactl").args(["get-default-source"]).output() {
        if out.status.success() {
            let def = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if !def.is_empty() && !def.ends_with(".monitor") {
                return vec![format!("--audio={}", def)];
            }
        }
    }
    if let Some(first) = list_audio_sources_impl().into_iter().next() {
        return vec![format!("--audio={}", first.name)];
    }
    vec!["--audio".to_string()]
}

#[tauri::command]
fn set_theme(theme: String) {
    let mut prefs = load_prefs();
    prefs.theme = if theme == "light" { "light" } else { "dark" }.to_string();
    save_prefs(&prefs);
}

#[tauri::command]
fn set_recording_format(format: String) {
    let mut prefs = load_prefs();
    prefs.recording_format = if format == "gif" { "gif" } else { "mp4" }.to_string();
    save_prefs(&prefs);
}

#[tauri::command]
fn dismiss_recents(paths: Vec<String>) {
    let mut prefs = load_prefs();
    let mut set: HashSet<String> = prefs.dismissed_recents.into_iter().collect();
    for p in paths {
        set.insert(p);
    }
    prefs.dismissed_recents = set.into_iter().collect();
    save_prefs(&prefs);
}

#[tauri::command]
fn restore_recents() {
    let mut prefs = load_prefs();
    prefs.dismissed_recents.clear();
    save_prefs(&prefs);
}

#[tauri::command]
fn capture_region(window: Window, fullscreen: bool) -> Result<Option<String>, String> {
    let prefs = load_prefs();
    let _ = window.hide();
    std::thread::sleep(std::time::Duration::from_millis(160));
    let res = run_wayland_capture(fullscreen, prefs.include_cursor);
    let _ = window.show();
    let _ = window.set_focus();
    match res? {
        Some(bytes) => Ok(Some(bytes_to_data_url(&bytes, "image/png"))),
        None => Ok(None),
    }
}

#[tauri::command]
fn capture_delayed(window: Window, seconds: u64) -> Result<Option<String>, String> {
    let prefs = load_prefs();
    let _ = window.hide();
    std::thread::sleep(std::time::Duration::from_secs(seconds.clamp(1, 10)));
    let res = run_wayland_capture(true, prefs.include_cursor);
    let _ = window.show();
    let _ = window.set_focus();
    match res? {
        Some(bytes) => Ok(Some(bytes_to_data_url(&bytes, "image/png"))),
        None => Ok(None),
    }
}

#[tauri::command]
fn open_captures_folder() -> Result<(), String> {
    open_path_external(save_dir().to_string_lossy().to_string())
}

#[tauri::command]
fn choose_save_folder() -> Result<Option<String>, String> {
    let current = save_dir().to_string_lossy().to_string();
    let out = Command::new("zenity")
        .args([
            "--file-selection",
            "--directory",
            "--title=Choose Grabby Save Folder",
            &format!("--filename={}/", current),
        ])
        .output()
        .or_else(|_| {
            Command::new("kdialog")
                .args(["--getexistingdirectory", &current])
                .output()
        })
        .map_err(|e| format!("Folder picker unavailable (install zenity): {}", e))?;

    if !out.status.success() {
        return Ok(None);
    }
    let chosen = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if chosen.is_empty() {
        return Ok(None);
    }
    let mut prefs = load_prefs();
    prefs.save_dir = Some(chosen.clone());
    save_prefs(&prefs);
    let _ = fs::create_dir_all(&chosen);
    Ok(Some(chosen))
}

#[tauri::command]
fn start_recording(window: Window, state: State<'_, AppState>) -> Result<bool, String> {
    {
        let guard = state.recording.lock().map_err(|e| e.to_string())?;
        if guard.is_some() {
            return Ok(false);
        }
    }

    let _ = window.hide();
    std::thread::sleep(std::time::Duration::from_millis(160));
    let geom = run_slurp("#F38BA8ee")?;
    let _ = window.show();
    let _ = window.set_focus();

    let Some(geom) = geom else {
        return Ok(false);
    };

    let temp_mp4 = env::temp_dir().join(format!(
        "grabby-rec-{}.mp4",
        Local::now().format("%Y%m%d%H%M%S")
    ));
    let _ = fs::remove_file(&temp_mp4);

    let prefs = load_prefs();
    let mut wf_args = resolve_wf_recorder_audio_args(&prefs);
    wf_args.push("-g".to_string());
    wf_args.push(geom);
    wf_args.push("-f".to_string());
    wf_args.push(temp_mp4.to_string_lossy().to_string());

    let child = Command::new("wf-recorder")
        .args(&wf_args)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("Failed to launch wf-recorder: {}", e))?;

    let mut guard = state.recording.lock().map_err(|e| e.to_string())?;
    *guard = Some(ActiveRecording { child, temp_mp4 });
    Ok(true)
}

fn app_socket_path() -> PathBuf {
    let runtime_dir = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir);
    runtime_dir.join("grabby-app.sock")
}

fn try_send_to_running_instance(payload: &InitialPayload) -> bool {
    let sock = app_socket_path();
    if let Ok(mut stream) = UnixStream::connect(&sock) {
        if let Ok(json) = serde_json::to_vec(payload) {
            if stream.write_all(&json).is_ok() && stream.flush().is_ok() {
                return true;
            }
        }
    }
    let _ = fs::remove_file(&sock);
    false
}

fn recording_state_path() -> PathBuf {
    let runtime_dir = env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(env::temp_dir);
    runtime_dir.join("grabby-rec.json")
}

fn is_pid_alive(pid: u32) -> bool {
    Path::new(&format!("/proc/{}", pid)).exists()
}

fn notify_user(icon: &str, title: &str, body: &str) {
    let _ = Command::new("notify-send")
        .args(["-a", "Grabby", "-i", icon, "-t", "3500", title, body])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
}

fn finalize_recording_file(temp_mp4: &Path, format: &str) -> Result<PathBuf, String> {
    let final_path = if format == "gif" {
        let dest = next_capture_path("gif");
        let status = Command::new("ffmpeg")
            .args([
                "-y",
                "-i",
                &temp_mp4.to_string_lossy(),
                "-vf",
                "fps=12,scale=min(960\\,iw):-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse",
                "-loop",
                "0",
                &dest.to_string_lossy(),
            ])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|e| format!("ffmpeg GIF conversion failed: {}", e))?;
        let _ = fs::remove_file(temp_mp4);
        if !status.success() {
            return Err("ffmpeg failed to encode GIF".to_string());
        }
        dest
    } else {
        let dest = next_capture_path("mp4");
        if fs::rename(temp_mp4, &dest).is_err() {
            fs::copy(temp_mp4, &dest).map_err(|e| format!("Failed to save MP4: {}", e))?;
            let _ = fs::remove_file(temp_mp4);
        }
        dest
    };

    // Copy file URI to Wayland clipboard (null stdio prevents wl-copy blocking)
    let uri = format!("file://{}\n", final_path.to_string_lossy());
    if let Ok(mut child) = Command::new("wl-copy")
        .args(["--type", "text/uri-list"])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        if let Some(stdin) = child.stdin.as_mut() {
            let _ = stdin.write_all(uri.as_bytes());
        }
        let _ = child.wait();
    }

    Ok(final_path)
}

fn extract_poster_data_url(media_path: &Path) -> Option<String> {
    let out = Command::new("ffmpeg")
        .args([
            "-v",
            "error",
            "-i",
            &media_path.to_string_lossy(),
            "-vframes",
            "1",
            "-f",
            "image2pipe",
            "-vcodec",
            "png",
            "-",
        ])
        .output()
        .ok()?;
    if !out.status.success() || out.stdout.is_empty() {
        return None;
    }
    Some(bytes_to_data_url(&out.stdout, "image/png"))
}

fn handle_cli_record_toggle(stop_only: bool, discard: bool) -> Result<Option<PathBuf>, String> {
    let state_path = recording_state_path();
    let existing = fs::read_to_string(&state_path)
        .ok()
        .and_then(|s| serde_json::from_str::<CliRecordingState>(&s).ok());

    if let Some(rec) = existing {
        let _ = fs::remove_file(&state_path);
        if is_pid_alive(rec.pid) {
            let _ = Command::new("kill")
                .args(["-INT", &rec.pid.to_string()])
                .status();
            // Wait up to 5s for wf-recorder to flush the MP4 moov atom and exit
            for _ in 0..100 {
                if !is_pid_alive(rec.pid) {
                    break;
                }
                std::thread::sleep(std::time::Duration::from_millis(50));
            }

            let temp_mp4 = PathBuf::from(&rec.temp_mp4);
            if discard || !temp_mp4.exists() {
                let _ = fs::remove_file(&temp_mp4);
                notify_user("media-record", "Recording Discarded", "Screen recording was discarded.");
                return Ok(None);
            }

            match finalize_recording_file(&temp_mp4, "mp4") {
                Ok(saved) => {
                    let name = saved
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("recording");
                    notify_user(
                        "camera-video",
                        "Recording Saved",
                        &format!("{} (copied to clipboard)", name),
                    );
                    return Ok(Some(saved));
                }
                Err(err) => {
                    notify_user("dialog-error", "Recording Failed", &err);
                    return Err(err);
                }
            }
        }
    }

    if stop_only || discard {
        return Ok(None);
    }

    let Some(geom) = run_slurp("#F38BA8ee")? else {
        return Ok(None);
    };

    let temp_mp4 = env::temp_dir().join(format!(
        "grabby-rec-{}.mp4",
        Local::now().format("%Y%m%d%H%M%S")
    ));
    let _ = fs::remove_file(&temp_mp4);

    let err_log = env::temp_dir().join("grabby-wf-recorder.err");
    let stderr_stdio = fs::File::create(&err_log)
        .map(Stdio::from)
        .unwrap_or_else(|_| Stdio::null());

    let prefs = load_prefs();
    let mut wf_args = resolve_wf_recorder_audio_args(&prefs);
    wf_args.push("-g".to_string());
    wf_args.push(geom);
    wf_args.push("-f".to_string());
    wf_args.push(temp_mp4.to_string_lossy().to_string());

    let mut child = Command::new("wf-recorder")
        .args(&wf_args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(stderr_stdio)
        .spawn()
        .map_err(|e| format!("Failed to launch wf-recorder: {}", e))?;

    std::thread::sleep(std::time::Duration::from_millis(140));
    if let Ok(Some(status)) = child.try_wait() {
        let stderr_msg = fs::read_to_string(&err_log).unwrap_or_default();
        let _ = fs::remove_file(&temp_mp4);
        let detail = stderr_msg.trim();
        let msg = if detail.is_empty() {
            format!("wf-recorder exited immediately ({})", status)
        } else {
            format!("wf-recorder failed: {}", detail)
        };
        notify_user("dialog-error", "Recording Failed", &msg);
        return Err(msg);
    }

    let rec_state = CliRecordingState {
        pid: child.id(),
        temp_mp4: temp_mp4.to_string_lossy().to_string(),
        format: prefs.recording_format,
    };
    if let Ok(json) = serde_json::to_string(&rec_state) {
        let _ = fs::write(&state_path, json);
    }

    notify_user(
        "media-record",
        "Recording Started",
        "Press your record keybind again to stop and save.",
    );
    Ok(None)
}

#[tauri::command]
fn export_gif_from_mp4(mp4_path: String) -> Result<String, String> {
    let src = PathBuf::from(&mp4_path);
    if !src.exists() {
        return Err(format!("Recording not found: {}", mp4_path));
    }
    let dest = next_capture_path("gif");
    let status = Command::new("ffmpeg")
        .args([
            "-y",
            "-i",
            &src.to_string_lossy(),
            "-vf",
            "fps=12,scale=min(960\\,iw):-1:flags=lanczos,split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse",
            "-loop",
            "0",
            &dest.to_string_lossy(),
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map_err(|e| format!("ffmpeg GIF conversion failed: {}", e))?;
    if !status.success() {
        return Err("ffmpeg failed to encode GIF".to_string());
    }

    let uri = format!("file://{}\n", dest.to_string_lossy());
    if let Ok(mut child) = Command::new("wl-copy")
        .args(["--type", "text/uri-list"])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        if let Some(stdin) = child.stdin.as_mut() {
            let _ = stdin.write_all(uri.as_bytes());
        }
        let _ = child.wait();
    }

    let name = dest
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("recording.gif");
    notify_user(
        "camera-video",
        "GIF Exported",
        &format!("{} (copied to clipboard)", name),
    );
    Ok(dest.to_string_lossy().to_string())
}

#[tauri::command]
fn stop_recording(
    format: String,
    discard: bool,
    state: State<'_, AppState>,
) -> Result<Option<String>, String> {
    let active = {
        let mut guard = state.recording.lock().map_err(|e| e.to_string())?;
        guard.take()
    };

    let Some(mut rec) = active else {
        return Ok(None);
    };

    let pid = rec.child.id().to_string();
    let _ = Command::new("kill").args(["-INT", &pid]).status();
    let _ = rec.child.wait();

    if discard || !rec.temp_mp4.exists() {
        let _ = fs::remove_file(&rec.temp_mp4);
        return Ok(None);
    }

    let final_path = finalize_recording_file(&rec.temp_mp4, &format)?;
    Ok(Some(final_path.to_string_lossy().to_string()))
}

#[tauri::command]
fn save_png(png_base64: String, existing_path: Option<String>) -> Result<String, String> {
    let bytes = decode_data_url(&png_base64)?;
    let target = existing_path
        .map(PathBuf::from)
        .unwrap_or_else(|| next_capture_path("png"));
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
    sorted_recent_paths(limit, true)
        .into_iter()
        .filter_map(|p| {
            let name = p.file_name()?.to_string_lossy().to_string();
            let ext = p
                .extension()
                .and_then(|e| e.to_str())
                .map(|e| e.to_ascii_lowercase())
                .unwrap_or_default();
            let data_url = match ext.as_str() {
                "png" => fs::read(&p).ok().map(|b| bytes_to_data_url(&b, "image/png")),
                "gif" => fs::read(&p).ok().map(|b| bytes_to_data_url(&b, "image/gif")),
                _ => None,
            };
            Some(RecentCapture {
                path: p.to_string_lossy().to_string(),
                name,
                ext,
                data_url,
            })
        })
        .collect()
}

#[tauri::command]
fn load_image_file(path: String) -> Result<String, String> {
    let bytes = fs::read(&path).map_err(|e| format!("Failed to read {}: {}", path, e))?;
    Ok(bytes_to_data_url(&bytes, "image/png"))
}

#[tauri::command]
fn open_path_external(path: String) -> Result<(), String> {
    Command::new("xdg-open")
        .arg(&path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("Failed to open {}: {}", path, e))?;
    Ok(())
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let initial = if args
        .iter()
        .any(|a| a == "--record" || a == "--stop" || a == "--discard")
    {
        let stop_only = args.iter().any(|a| a == "--stop");
        let discard = args.iter().any(|a| a == "--discard");
        match handle_cli_record_toggle(stop_only, discard) {
            Ok(Some(saved_path)) => InitialPayload {
                data_url: extract_poster_data_url(&saved_path),
                path: None,
                auto_record: false,
                recorded_path: Some(saved_path.to_string_lossy().to_string()),
            },
            Ok(None) => return,
            Err(err) => {
                eprintln!("grabby: {}", err);
                std::process::exit(1);
            }
        }
    } else {
        match resolve_initial_capture() {
            Ok(Some(payload)) => payload,
            Ok(None) => return, // User cancelled slurp
            Err(err) => {
                eprintln!("grabby: {}", err);
                std::process::exit(1);
            }
        }
    };

    if try_send_to_running_instance(&initial) {
        return;
    }

    tauri::Builder::default()
        .manage(AppState {
            initial: Mutex::new(Some(initial)),
            recording: Mutex::new(None),
        })
        .setup(|app| {
            if let Some(win) = app.get_webview_window("main") {
                let _ = win.set_focus();
            }

            let sock_path = app_socket_path();
            let _ = fs::remove_file(&sock_path);
            if let Ok(listener) = UnixListener::bind(&sock_path) {
                let app_handle = app.handle().clone();
                std::thread::spawn(move || {
                    for stream in listener.incoming().flatten() {
                        let mut stream = stream;
                        let mut buf = Vec::new();
                        if stream.read_to_end(&mut buf).is_ok() {
                            if let Ok(payload) = serde_json::from_slice::<InitialPayload>(&buf) {
                                if let Some(win) = app_handle.get_webview_window("main") {
                                    let _ = win.show();
                                    let _ = win.set_focus();
                                }
                                let _ = app_handle.emit("load-external-payload", payload);
                            }
                        }
                    }
                });
            }
            Ok(())
        })
        .on_window_event(|_win, event| {
            if matches!(event, tauri::WindowEvent::Destroyed) {
                let _ = fs::remove_file(app_socket_path());
            }
        })
        .invoke_handler(tauri::generate_handler![
            get_initial_image,
            get_prefs,
            set_include_cursor,
            set_record_audio,
            set_audio_source,
            list_audio_sources,
            set_theme,
            set_recording_format,
            dismiss_recents,
            restore_recents,
            capture_region,
            capture_delayed,
            open_captures_folder,
            choose_save_folder,
            start_recording,
            stop_recording,
            export_gif_from_mp4,
            save_png,
            copy_png,
            list_recent_captures,
            load_image_file,
            open_path_external
        ])
        .run(tauri::generate_context!())
        .expect("error while running Grabby");
}
