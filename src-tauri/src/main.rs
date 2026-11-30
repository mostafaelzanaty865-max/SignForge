#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command};
use std::sync::Mutex;
use std::time::{Duration, Instant};

#[cfg(target_os = "windows")]
use std::os::windows::io::AsRawHandle;
#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Manager, RunEvent, Url, WindowEvent,
};

struct BackendState {
    child: Mutex<Option<Child>>,
    port: u16,
    #[cfg(target_os = "windows")]
    _job_handle: isize,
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
        if ok != 0 {
            unsafe { AssignProcessToJobObject(job, process_handle) };
        }
        job
    }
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
    let mut buf = [0u8; 1024];
    let n = match stream.read(&mut buf) {
        Ok(n) if n > 0 => n,
        _ => return false,
    };
    let text = String::from_utf8_lossy(&buf[..n]);
    text.contains("200 OK") && text.contains("SignForge")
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

fn find_standalone_engine() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let exe_dir = exe.parent()?;
    let candidates = [
        exe_dir.join("engine").join("signforge-engine.exe"),
        exe_dir.join("resources").join("engine").join("signforge-engine.exe"),
        exe_dir.join("signforge-engine.exe"),
    ];
    for c in candidates {
        if c.is_file() {
            return Some(c);
        }
    }
    None
}

fn find_dev_backend_dir() -> Option<PathBuf> {
    if let Ok(exe) = std::env::current_exe() {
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

fn spawn_backend_if_needed() -> (Option<Child>, u16, isize) {
    let (port, already_running) = pick_available_port();
    if already_running {
        return (None, port, 0);
    }

    let port_str = port.to_string();
    let mut cmd = if let Some(engine_exe) = find_standalone_engine() {
        let mut c = Command::new(&engine_exe);
        c.env("SIGNFORGE_PORT", &port_str);
        if let Some(parent) = engine_exe.parent() {
            c.current_dir(parent);
        }
        c
    } else if let Some(backend_dir) = find_dev_backend_dir() {
        let venv_python = backend_dir.join(".venv").join("Scripts").join("python.exe");
        let mut c = if venv_python.is_file() {
            let mut p = Command::new(venv_python);
            p.args(["-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", &port_str]);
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
        c.current_dir(&backend_dir);
        c
    } else {
        return (None, port, 0);
    };

    #[cfg(target_os = "windows")]
    cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(_) => return (None, port, 0),
    };

    #[cfg(target_os = "windows")]
    let job_handle = win32::bind_child_to_kill_on_close_job(child.as_raw_handle() as isize);
    #[cfg(not(target_os = "windows"))]
    let job_handle: isize = 0;

    let deadline = Instant::now() + Duration::from_secs(30);
    while Instant::now() < deadline {
        if check_signforge_health(port) {
            break;
        }
        // Fail fast if engine exited unexpectedly instead of stalling 30s with no UI
        if let Ok(Some(_)) = child.try_wait() {
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }

    (Some(child), port, job_handle)
}

fn trigger_shield_refresh(port: u16) {
    std::thread::spawn(move || {
        if let Ok(addr) = format!("127.0.0.1:{}", port).parse() {
            if let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_secs(2)) {
                let req = format!(
                    "POST /api/shield/refresh-all HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    port
                );
                let _ = stream.write_all(req.as_bytes());
            }
        }
    });
}

fn kill_owned_backend(state: &BackendState) {
    if let Ok(mut guard) = state.child.lock() {
        if let Some(mut child) = guard.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn main() {
    #[cfg(target_os = "windows")]
    let _single_instance_guard = match win32::acquire_single_instance() {
        Some(h) => h,
        None => return,
    };

    let (backend_child, active_port, job_handle) = spawn_backend_if_needed();

    tauri::Builder::default()
        .manage(BackendState {
            child: Mutex::new(backend_child),
            port: active_port,
            #[cfg(target_os = "windows")]
            _job_handle: job_handle,
        })
        .setup(move |app| {
            // If engine fell back to a non-default port, navigate the main window to it cleanly
            if active_port != DEFAULT_PORT {
                if let Some(win) = app.get_webview_window("main") {
                    if let Ok(url) = Url::parse(&format!("http://127.0.0.1:{}", active_port)) {
                        let _ = win.navigate(url);
                    }
                }
            }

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

            let _tray = TrayIconBuilder::new()
                .icon(app.default_window_icon().unwrap().clone())
                .menu(&menu)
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
                        let port = app.state::<BackendState>().port;
                        trigger_shield_refresh(port);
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
        })
        .on_window_event(|window, event| {
            // Hide to tray on close so 7-Day Auto-Refresh Shield keeps running
            if let WindowEvent::CloseRequested { api, .. } = event {
                let _ = window.hide();
                api.prevent_close();
            }
        })
        .build(tauri::generate_context!())
        .expect("error while building SignForge desktop shell")
        .run(|app_handle, event| {
            if let RunEvent::Exit = event {
                kill_owned_backend(&app_handle.state::<BackendState>());
            }
        });
}
