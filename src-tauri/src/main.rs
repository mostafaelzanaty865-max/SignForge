#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, AtomicU16, Ordering};
#[cfg(target_os = "windows")]
use std::sync::atomic::AtomicIsize;
use std::sync::Mutex;
use std::time::{Duration, Instant};

#[cfg(target_os = "windows")]
use std::os::windows::io::AsRawHandle;
#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    webview::NewWindowResponse,
    Manager, RunEvent, Url, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};

struct BackendState {
    child: Mutex<Option<Child>>,
    port: AtomicU16,
    backend_ready: AtomicBool,
    tray_available: AtomicBool,
    #[cfg(target_os = "windows")]
    job_handle: AtomicIsize,
}

#[cfg(target_os = "windows")]
impl Drop for BackendState {
    fn drop(&mut self) {
        let h = self.job_handle.swap(0, Ordering::SeqCst);
        if h != 0 {
            win32::close_handle(h);
        }
    }
}

const DEFAULT_PORT: u16 = 18420;

#[cfg(target_os = "windows")]
mod win32 {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::ptr;

    pub const ERROR_ALREADY_EXISTS: u32 = 183;
    const JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS: u32 = 9;
    const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: u32 = 0x0000_2000;
    const SW_RESTORE: i32 = 9;

    #[repr(C)]
    #[derive(Default)]
    struct JobObjectBasicLimitInformation {
        per_process_user_time_limit: i64,
        per_job_user_time_limit: i64,
        limit_flags: u32,
        minimum_working_set_size: usize,
        maximum_working_set_size: usize,
        active_process_limit: u32,
        affinity: usize,
        priority_class: u32,
        scheduling_class: u32,
    }

    #[repr(C)]
    #[derive(Default)]
    struct IoCounters {
        read_operation_count: u64,
        write_operation_count: u64,
        other_operation_count: u64,
        read_transfer_count: u64,
        write_transfer_count: u64,
        other_transfer_count: u64,
    }

    #[repr(C)]
    #[derive(Default)]
    struct JobObjectExtendedLimitInformation {
        basic_limit_information: JobObjectBasicLimitInformation,
        io_info: IoCounters,
        process_memory_limit: usize,
        job_memory_limit: usize,
        peak_process_memory_used: usize,
        peak_job_memory_used: usize,
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateMutexW(attrs: *mut core::ffi::c_void, initial_owner: i32, name: *const u16) -> isize;
        fn GetLastError() -> u32;
        fn CreateJobObjectW(attrs: *mut core::ffi::c_void, name: *const u16) -> isize;
        fn SetInformationJobObject(
            job: isize,
            info_class: u32,
            info: *const core::ffi::c_void,
            info_len: u32,
        ) -> i32;
        fn AssignProcessToJobObject(job: isize, process: isize) -> i32;
        fn CloseHandle(handle: isize) -> i32;
    }

    #[link(name = "user32")]
    extern "system" {
        fn FindWindowW(class_name: *const u16, window_name: *const u16) -> isize;
        fn ShowWindow(hwnd: isize, cmd_show: i32) -> i32;
        fn SetForegroundWindow(hwnd: isize) -> i32;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn close_handle(handle: isize) {
        if handle != 0 {
            unsafe {
                CloseHandle(handle);
            }
        }
    }

    /// Acquire a per-session named mutex. Returns Some(handle) if we are the first instance,
    /// or None if another SignForge instance is already running (focusing its window first).
    pub fn acquire_single_instance() -> Option<isize> {
        let name = to_wide("Local\\SignForge_SingleInstance_v1");
        let handle = unsafe { CreateMutexW(ptr::null_mut(), 0, name.as_ptr()) };
        if handle == 0 {
            return Some(0);
        }
        let err = unsafe { GetLastError() };
        if err == ERROR_ALREADY_EXISTS {
            let title = to_wide("SignForge");
            let hwnd = unsafe { FindWindowW(ptr::null(), title.as_ptr()) };
            if hwnd != 0 {
                unsafe {
                    ShowWindow(hwnd, SW_RESTORE);
                    SetForegroundWindow(hwnd);
                }
            }
            unsafe { CloseHandle(handle) };
            return None;
        }
        Some(handle)
    }

    /// Bind child process to a Windows Job Object with KILL_ON_JOB_CLOSE so crashes/Task Manager kills never leak orphans.
    pub fn bind_child_to_kill_on_close_job(process_handle: isize) -> isize {
        let job = unsafe { CreateJobObjectW(ptr::null_mut(), ptr::null()) };
        if job == 0 {
            return 0;
        }
        let mut info = JobObjectExtendedLimitInformation::default();
        info.basic_limit_information.limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let ok = unsafe {
            SetInformationJobObject(
                job,
                JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS,
                (&info as *const JobObjectExtendedLimitInformation).cast(),
                std::mem::size_of::<JobObjectExtendedLimitInformation>() as u32,
            )
        };
        if ok == 0 {
            unsafe { CloseHandle(job) };
            return 0;
        }
        let assigned = unsafe { AssignProcessToJobObject(job, process_handle) };
        if assigned == 0 {
            unsafe { CloseHandle(job) };
            return 0;
        }
        job
    }
}

/// Safely open an external http(s) URL in the OS default browser without shell interpolation.
fn open_external_url(url: &Url) {
    let scheme = url.scheme();
    if scheme != "https" && scheme != "http" {
        return;
    }
    let url_str = url.as_str().to_string();
    std::thread::spawn(move || {
        #[cfg(target_os = "windows")]
        {
            let mut cmd = Command::new("rundll32.exe");
            cmd.args(["url.dll,FileProtocolHandler", &url_str]);
            cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW
            let _ = cmd.spawn();
        }
        #[cfg(target_os = "macos")]
        {
            let _ = Command::new("open").arg(&url_str).spawn();
        }
        #[cfg(all(unix, not(target_os = "macos")))]
        {
            let _ = Command::new("xdg-open").arg(&url_str).spawn();
        }
    });
}

fn check_signforge_health(port: u16) -> bool {
    let addr = match format!("127.0.0.1:{}", port).parse() {
        Ok(a) => a,
        Err(_) => return false,
    };
    let mut stream = match TcpStream::connect_timeout(&addr, Duration::from_millis(350)) {
        Ok(s) => s,
        Err(_) => return false,
    };
    let _ = stream.set_read_timeout(Some(Duration::from_millis(700)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));
    let req = format!(
        "GET /api/health HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nConnection: close\r\n\r\n",
        port
    );
    if stream.write_all(req.as_bytes()).is_err() {
        return false;
    }
    let mut buf = [0u8; 4096];
    let mut total = 0usize;
    while total < buf.len() {
        match stream.read(&mut buf[total..]) {
            Ok(0) => break,
            Ok(n) => total += n,
            Err(_) => break,
        }
    }
    if total == 0 {
        return false;
    }
    let text = String::from_utf8_lossy(&buf[..total]);
    let Some((headers, body)) = text.split_once("\r\n\r\n") else {
        return false;
    };
    let status_line = headers.lines().next().unwrap_or("");
    if !(status_line.starts_with("HTTP/1.1 200") || status_line.starts_with("HTTP/1.0 200")) {
        return false;
    }
    let trimmed_body = body.trim();
    // Handle chunked or plain JSON bodies gracefully by finding the JSON object bounds
    let json_slice = match (trimmed_body.find('{'), trimmed_body.rfind('}')) {
        (Some(start), Some(end)) if end >= start => &trimmed_body[start..=end],
        _ => return false,
    };
    match serde_json::from_str::<serde_json::Value>(json_slice) {
        Ok(v) => {
            v.get("status").and_then(|s| s.as_str()) == Some("ok")
                && v.get("app").and_then(|s| s.as_str()) == Some("SignForge")
        }
        Err(_) => false,
    }
}

fn pick_available_port() -> (u16, bool) {
    // 1. Reuse already-running SignForge engine on DEFAULT_PORT if verified healthy
    if check_signforge_health(DEFAULT_PORT) {
        return (DEFAULT_PORT, true);
    }
    // 2. Prefer DEFAULT_PORT if free
    if TcpListener::bind(("127.0.0.1", DEFAULT_PORT)).is_ok() {
        return (DEFAULT_PORT, false);
    }
    // 3. Port 18420 is occupied by a foreign application — allocate a guaranteed-free loopback port
    if let Ok(listener) = TcpListener::bind(("127.0.0.1", 0)) {
        if let Ok(addr) = listener.local_addr() {
            return (addr.port(), false);
        }
    }
    (DEFAULT_PORT, false)
}

fn current_exe_canonical() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    Some(std::fs::canonicalize(&exe).unwrap_or(exe))
}

fn find_standalone_engine() -> Option<PathBuf> {
    let exe = current_exe_canonical()?;
    let exe_dir = exe.parent()?;
    let bin_name = if cfg!(target_os = "windows") {
        "signforge-engine.exe"
    } else {
        "signforge-engine"
    };
    #[allow(unused_mut)]
    let mut candidates = vec![
        exe_dir.join("engine").join(bin_name),
        exe_dir.join("resources").join("engine").join(bin_name),
        exe_dir.join("../Resources/engine").join(bin_name),
        exe_dir.join("../lib/signforge/engine").join(bin_name),
        exe_dir.join(bin_name),
    ];
    #[cfg(target_os = "linux")]
    {
        candidates.push(PathBuf::from("/usr/lib/signforge/engine").join(bin_name));
        candidates.push(PathBuf::from("/usr/share/signforge/engine").join(bin_name));
    }
    for c in candidates {
        if c.is_file() {
            return Some(c);
        }
    }
    None
}

fn find_dev_backend_dir() -> Option<PathBuf> {
    if let Some(exe) = current_exe_canonical() {
        let mut cur = exe.parent().map(|p| p.to_path_buf());
        for _ in 0..6 {
            if let Some(dir) = cur {
                let candidate = dir.join("backend");
                if candidate.join("main.py").is_file() {
                    return Some(candidate);
                }
                cur = dir.parent().map(|p| p.to_path_buf());
            }
        }
    }
    if let Ok(cwd) = std::env::current_dir() {
        let candidate = cwd.join("backend");
        if candidate.join("main.py").is_file() {
            return Some(candidate);
        }
        if cwd.join("main.py").is_file() {
            return Some(cwd);
        }
    }
    None
}

fn spawn_backend_if_needed() -> (Option<Child>, u16, isize, Result<(), String>) {
    let (port, already_running) = pick_available_port();
    if already_running {
        return (None, port, 0, Ok(()));
    }

    let port_str = port.to_string();
    let parent_pid = std::process::id().to_string();
    let mut cmd = if let Some(engine_exe) = find_standalone_engine() {
        let mut c = Command::new(&engine_exe);
        c.env("SIGNFORGE_PORT", &port_str);
        c.env("SIGNFORGE_PARENT_PID", &parent_pid);
        if let Some(parent) = engine_exe.parent() {
            c.current_dir(parent);
        }
        c
    } else if let Some(backend_dir) = find_dev_backend_dir() {
        let venv_python = if cfg!(target_os = "windows") {
            backend_dir.join(".venv").join("Scripts").join("python.exe")
        } else {
            backend_dir.join(".venv").join("bin").join("python3")
        };
        let mut c = if venv_python.is_file() {
            let mut p = Command::new(venv_python);
            p.args([
                "-m",
                "uvicorn",
                "main:app",
                "--host",
                "127.0.0.1",
                "--port",
                &port_str,
            ]);
            p
        } else {
            let mut p = Command::new("uv");
            p.args([
                "run",
                "--no-sync",
                "uvicorn",
                "main:app",
                "--host",
                "127.0.0.1",
                "--port",
                &port_str,
            ]);
            p
        };
        c.env("SIGNFORGE_PORT", &port_str);
        c.env("SIGNFORGE_PARENT_PID", &parent_pid);
        c.current_dir(&backend_dir);
        c
    } else {
        let expected_bin = if cfg!(target_os = "windows") {
            "engine/signforge-engine.exe"
        } else {
            "engine/signforge-engine"
        };
        return (
            None,
            port,
            0,
            Err(format!(
                "SignForge Engine executable ({}) was not found next to the SignForge app.",
                expected_bin
            )),
        );
    };

    #[cfg(target_os = "windows")]
    cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            return (
                None,
                port,
                0,
                Err(format!("Could not launch SignForge Engine process: {}", e)),
            );
        }
    };

    #[cfg(target_os = "windows")]
    let job_handle = win32::bind_child_to_kill_on_close_job(child.as_raw_handle() as isize);
    #[cfg(not(target_os = "windows"))]
    let job_handle: isize = 0;

    let mut healthy = false;
    let mut exit_reason: Option<String> = None;
    let deadline = Instant::now() + Duration::from_secs(30);
    while Instant::now() < deadline {
        if check_signforge_health(port) {
            healthy = true;
            break;
        }
        // Fail fast if engine exited unexpectedly instead of stalling 30s with no UI
        if let Ok(Some(status)) = child.try_wait() {
            exit_reason = Some(format!(
                "SignForge Engine exited unexpectedly before becoming ready ({}).",
                status
            ));
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }

    if healthy {
        (Some(child), port, job_handle, Ok(()))
    } else {
        let _ = child.kill();
        let _ = child.wait();
        #[cfg(target_os = "windows")]
        win32::close_handle(job_handle);
        let reason = exit_reason.unwrap_or_else(|| {
            format!(
                "SignForge Engine did not respond on 127.0.0.1:{} within 30 seconds.",
                port
            )
        });
        (None, port, 0, Err(reason))
    }
}

fn encode_html_data_url(html: &str) -> String {
    let mut encoded = String::with_capacity(html.len() * 2);
    for b in html.as_bytes() {
        match *b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                encoded.push(*b as char);
            }
            _ => {
                encoded.push_str(&format!("%{:02X}", b));
            }
        }
    }
    format!("data:text/html;charset=utf-8,{}", encoded)
}

fn build_splash_data_url() -> String {
    let html = r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><title>SignForge</title>
<style>body{margin:0;background:#141415;color:#ededed;font-family:system-ui,-apple-system,Segoe UI,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh}
.wrap{display:flex;flex-direction:column;align-items:center;gap:14px;text-align:center}
.spin{width:28px;height:28px;border:2.5px solid rgba(237,237,237,0.14);border-top-color:#3b82f6;border-radius:50%;animation:s .8s linear infinite}
@keyframes s{to{transform:rotate(360deg)}}
.t{font-size:16px;font-weight:500}.sub{font-size:13px;color:#85858b}</style></head>
<body><div class="wrap"><div class="spin"></div><div class="t">SignForge</div><div class="sub">Starting local signing engine… · جاري تشغيل محرك التوقيع المحلي…</div></div></body></html>"#;
    encode_html_data_url(html)
}

fn build_startup_error_data_url(reason: &str) -> String {
    let escaped = reason
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;");
    let log_path = if cfg!(target_os = "windows") {
        r"%LOCALAPPDATA%\SignForge\engine.log"
    } else if cfg!(target_os = "macos") {
        "~/Library/Application Support/SignForge/engine.log"
    } else {
        "~/.local/share/signforge/engine.log"
    };
    let html = format!(
        r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><title>SignForge Startup Error</title>
<style>body{{margin:0;background:#0d0e11;color:#f3f4f6;font-family:system-ui,-apple-system,Segoe UI,sans-serif;display:flex;align-items:center;justify-content:center;min-height:100vh;padding:24px;box-sizing:border-box}}
.card{{max-width:560px;width:100%;background:#16181d;border:1px solid #2b2f3a;border-radius:14px;padding:28px}}
h1{{margin:0 0 10px;font-size:20px;color:#fff}}p{{margin:0 0 12px;color:#a1a7b3;line-height:1.6;font-size:14px}}
.ar{{direction:rtl;text-align:right;border-top:1px solid #262a34;padding-top:14px;margin-top:16px}}
code{{display:block;background:#0b0c0f;border:1px solid #262a34;border-radius:8px;padding:10px 12px;color:#fca5a5;font-size:12px;word-break:break-word;margin:10px 0}}</style></head>
<body><div class="card"><h1>SignForge Engine Failed to Start</h1>
<p>The local signing engine could not initialize. Close this window, check your security or antivirus exclusions, and inspect <b>{log_path}</b> for details.</p>
<code>{escaped}</code>
<div class="ar"><h1>تعذر تشغيل محرك SignForge</h1>
<p>لم يتمكن المحرك المحلي من البدء. أغلق هذه النافذة، وتأكد من عدم حظر الملف من برنامج الحماية، وراجع ملف السجل <b>{log_path}</b>.</p>
</div></div></body></html>"#
    );
    encode_html_data_url(&html)
}

fn trigger_shield_refresh(port: u16) {
    std::thread::spawn(move || {
        if let Ok(addr) = format!("127.0.0.1:{}", port).parse() {
            if let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_secs(2)) {
                let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let req = format!(
                    "POST /api/shield/refresh-all HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    port
                );
                if stream.write_all(req.as_bytes()).is_ok() {
                    let mut drain = [0u8; 512];
                    let _ = stream.read(&mut drain);
                }
            }
        }
    });
}

fn request_graceful_shutdown(port: u16) {
    if let Ok(addr) = format!("127.0.0.1:{}", port).parse() {
        if let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_millis(350)) {
            let _ = stream.set_write_timeout(Some(Duration::from_millis(350)));
            let _ = stream.set_read_timeout(Some(Duration::from_millis(350)));
            let req = format!(
                "POST /api/system/shutdown HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                port
            );
            let _ = stream.write_all(req.as_bytes());
            let mut drain = [0u8; 256];
            let _ = stream.read(&mut drain);
        }
    }
}

fn kill_owned_backend(state: &BackendState) {
    if let Ok(mut guard) = state.child.lock() {
        if let Some(mut child) = guard.take() {
            let port = state.port.load(Ordering::Relaxed);
            // Give the FastAPI lifespan a graceful window to flush SQLite WAL & background tasks
            request_graceful_shutdown(port);
            let deadline = Instant::now() + Duration::from_millis(2500);
            let mut exited = false;
            while Instant::now() < deadline {
                match child.try_wait() {
                    Ok(Some(_)) => {
                        exited = true;
                        break;
                    }
                    Ok(None) => std::thread::sleep(Duration::from_millis(100)),
                    Err(_) => break,
                }
            }
            if !exited {
                let _ = child.kill();
                let _ = child.wait();
            }
        }
    }
    #[cfg(target_os = "windows")]
    {
        let h = state.job_handle.swap(0, Ordering::SeqCst);
        if h != 0 {
            win32::close_handle(h);
        }
    }
}

fn main() {
    #[cfg(target_os = "windows")]
    let _single_instance_guard = match win32::acquire_single_instance() {
        Some(h) => h,
        None => return,
    };

    tauri::Builder::default()
        .manage(BackendState {
            child: Mutex::new(None),
            port: AtomicU16::new(DEFAULT_PORT),
            backend_ready: AtomicBool::new(false),
            tray_available: AtomicBool::new(false),
            #[cfg(target_os = "windows")]
            job_handle: AtomicIsize::new(0),
        })
        .setup(|app| {
            let splash_url = Url::parse(&build_splash_data_url())
                .unwrap_or_else(|_| Url::parse("about:blank").expect("valid about:blank"));

            let win = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(splash_url))
                .title("SignForge")
                .inner_size(1320.0, 840.0)
                .min_inner_size(1024.0, 680.0)
                .resizable(true)
                .center()
                .disable_drag_drop_handler()
                .on_new_window(|url, _features| {
                    open_external_url(&url);
                    NewWindowResponse::Deny
                })
                .build()?;

            // Spawn & health-check backend asynchronously so splash renders immediately
            let handle = app.handle().clone();
            let win_clone = win.clone();
            std::thread::spawn(move || {
                let (backend_child, active_port, job_handle, startup_result) =
                    spawn_backend_if_needed();
                let state = handle.state::<BackendState>();
                state.port.store(active_port, Ordering::Relaxed);
                #[cfg(target_os = "windows")]
                state.job_handle.store(job_handle, Ordering::SeqCst);
                #[cfg(not(target_os = "windows"))]
                let _ = job_handle;

                if let Ok(mut guard) = state.child.lock() {
                    *guard = backend_child;
                }

                match startup_result {
                    Ok(()) => {
                        state.backend_ready.store(true, Ordering::Relaxed);
                        if let Ok(url) = Url::parse(&format!("http://127.0.0.1:{}", active_port)) {
                            let _ = win_clone.navigate(url);
                        }
                    }
                    Err(err_msg) => {
                        state.backend_ready.store(false, Ordering::Relaxed);
                        let data_url = build_startup_error_data_url(&err_msg);
                        if let Ok(url) = Url::parse(&data_url) {
                            let _ = win_clone.navigate(url);
                        }
                    }
                }
            });

            // System tray is optional (headless / minimal Linux desktops may lack AppIndicator)
            let tray_result = (|| -> tauri::Result<()> {
                let open_i = MenuItem::with_id(app, "open", "Open SignForge", true, None::<&str>)?;
                let refresh_i = MenuItem::with_id(
                    app,
                    "refresh",
                    "Scan & Refresh Expiring Apps",
                    true,
                    None::<&str>,
                )?;
                let quit_i = MenuItem::with_id(app, "quit", "Quit SignForge", true, None::<&str>)?;
                let menu = Menu::with_items(app, &[&open_i, &refresh_i, &quit_i])?;

                let mut tray_builder = TrayIconBuilder::new();
                if let Some(icon) = app.default_window_icon() {
                    tray_builder = tray_builder.icon(icon.clone());
                }
                let _tray = tray_builder
                    .menu(&menu)
                    .show_menu_on_left_click(false)
                    .tooltip("SignForge — 7-Day Renewal Shield")
                    .on_menu_event(|app, event| match event.id.as_ref() {
                        "open" => {
                            if let Some(win) = app.get_webview_window("main") {
                                let _ = win.show();
                                let _ = win.unminimize();
                                let _ = win.set_focus();
                            }
                        }
                        "refresh" => {
                            let state = app.state::<BackendState>();
                            if state.backend_ready.load(Ordering::Relaxed) {
                                trigger_shield_refresh(state.port.load(Ordering::Relaxed));
                            }
                        }
                        "quit" => {
                            kill_owned_backend(&app.state::<BackendState>());
                            app.exit(0);
                        }
                        _ => {}
                    })
                    .on_tray_icon_event(|tray, event| {
                        if let TrayIconEvent::Click {
                            button: MouseButton::Left,
                            button_state: MouseButtonState::Up,
                            ..
                        } = event
                        {
                            let app = tray.app_handle();
                            if let Some(win) = app.get_webview_window("main") {
                                let _ = win.show();
                                let _ = win.unminimize();
                                let _ = win.set_focus();
                            }
                        }
                    })
                    .build(app)?;
                Ok(())
            })();

            if tray_result.is_ok() {
                app.state::<BackendState>()
                    .tray_available
                    .store(true, Ordering::Relaxed);
            }

            Ok(())
        })
        .on_window_event(|window, event| {
            // Hide to tray on close only when BOTH the engine is healthy AND a tray icon exists;
            // otherwise let the window close & terminate cleanly.
            if let WindowEvent::CloseRequested { api, .. } = event {
                let state = window.state::<BackendState>();
                let ready = state.backend_ready.load(Ordering::Relaxed);
                let has_tray = state.tray_available.load(Ordering::Relaxed);
                if ready && has_tray {
                    let _ = window.hide();
                    api.prevent_close();
                }
            }
        })
        .build(tauri::generate_context!())
        .expect("error while building SignForge desktop shell")
        .run(|app_handle, event| match event {
            #[cfg(target_os = "macos")]
            RunEvent::Reopen {
                has_visible_windows,
                ..
            } => {
                if !has_visible_windows {
                    if let Some(win) = app_handle.get_webview_window("main") {
                        let _ = win.show();
                        let _ = win.unminimize();
                        let _ = win.set_focus();
                    }
                }
            }
            RunEvent::Exit => {
                kill_owned_backend(&app_handle.state::<BackendState>());
            }
            _ => {}
        });
}
