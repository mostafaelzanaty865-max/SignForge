#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::io::Write;
use std::net::TcpStream;
use std::path::PathBuf;
use std::process::{Child, Command};
use std::sync::Mutex;
use std::time::{Duration, Instant};

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

use tauri::{
    menu::{Menu, MenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Manager, RunEvent, WindowEvent,
};

struct BackendState(Mutex<Option<Child>>);

const BACKEND_ADDR: &str = "127.0.0.1:18420";

fn backend_reachable() -> bool {
    TcpStream::connect_timeout(&BACKEND_ADDR.parse().unwrap(), Duration::from_millis(250)).is_ok()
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

fn spawn_backend_if_needed() -> Option<Child> {
    if backend_reachable() {
        return None;
    }

    let mut cmd = if let Some(engine_exe) = find_standalone_engine() {
        let mut c = Command::new(&engine_exe);
        if let Some(parent) = engine_exe.parent() {
            c.current_dir(parent);
        }
        c
    } else {
        let backend_dir = find_dev_backend_dir()?;
        let venv_python = backend_dir.join(".venv").join("Scripts").join("python.exe");
        let mut c = if venv_python.is_file() {
            let mut p = Command::new(venv_python);
            p.args(["-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "18420"]);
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
                "18420",
            ]);
            p
        };
        c.current_dir(&backend_dir);
        c
    };

    #[cfg(target_os = "windows")]
    cmd.creation_flags(0x08000000); // CREATE_NO_WINDOW

    let child = cmd.spawn().ok()?;

    let deadline = Instant::now() + Duration::from_secs(30);
    while Instant::now() < deadline {
        if backend_reachable() {
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }

    Some(child)
}

fn trigger_shield_refresh() {
    std::thread::spawn(|| {
        if let Ok(mut stream) =
            TcpStream::connect_timeout(&BACKEND_ADDR.parse().unwrap(), Duration::from_secs(2))
        {
            let req = "POST /api/shield/refresh-all HTTP/1.1\r\nHost: 127.0.0.1:18420\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            let _ = stream.write_all(req.as_bytes());
        }
    });
}

fn kill_owned_backend(state: &BackendState) {
    if let Ok(mut guard) = state.0.lock() {
        if let Some(mut child) = guard.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn main() {
    let backend_child = spawn_backend_if_needed();

    tauri::Builder::default()
        .manage(BackendState(Mutex::new(backend_child)))
        .setup(|app| {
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
                        trigger_shield_refresh();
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
