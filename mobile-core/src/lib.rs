// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

pub mod device_ops;
pub mod jobs;
pub mod profile_parser;

use crate::device_ops::{DEFAULT_LOOPBACK_VPN_IP, check_local_vpn, inspect_device_apps};
use crate::jobs::{JobStore, SideloadRequest, TwoFactorSubmitRequest, run_sideload_job};
use crate::profile_parser::validate_pairing_file;
use serde_json::json;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use tokio::runtime::Runtime;

const ENGINE_VERSION: &str = env!("CARGO_PKG_VERSION");

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static JOB_STORE: OnceLock<Arc<JobStore>> = OnceLock::new();
static DATA_DIR: OnceLock<Mutex<PathBuf>> = OnceLock::new();
static CRYPTO_INIT: OnceLock<()> = OnceLock::new();

fn ensure_runtime() -> &'static Runtime {
    CRYPTO_INIT.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let _ = isideload::init();
    });
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(2)
            .thread_name("sf-mobile-core")
            .build()
            .expect("Failed to create Tokio runtime for SignForge Mobile")
    })
}

fn job_store() -> Arc<JobStore> {
    JOB_STORE.get_or_init(|| Arc::new(JobStore::default())).clone()
}

fn get_data_dir() -> PathBuf {
    let lock = DATA_DIR.get_or_init(|| Mutex::new(std::env::temp_dir().join("signforge_mobile")));
    lock.lock()
        .map(|g| g.clone())
        .unwrap_or_else(|_| std::env::temp_dir().join("signforge_mobile"))
}

fn cstr_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .ok()
        .map(|s| s.to_string())
}

fn json_to_c_char(value: serde_json::Value) -> *mut c_char {
    let s = value.to_string();
    CString::new(s)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"CString nul byte"}"#).unwrap())
        .into_raw()
}

fn ffi_guard<F: FnOnce() -> serde_json::Value>(f: F) -> *mut c_char {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(v) => json_to_c_char(v),
        Err(_) => json_to_c_char(json!({
            "ok": false,
            "error": "Unexpected panic inside signforge-core"
        })),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_init(data_dir: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let _ = ensure_runtime();
        let _ = job_store();
        let resolved = cstr_to_string(data_dir)
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| std::env::temp_dir().join("signforge_mobile"));

        if let Err(e) = std::fs::create_dir_all(&resolved) {
            return json!({
                "ok": false,
                "error": format!("Cannot create SignForge data directory: {e}")
            });
        }

        let lock = DATA_DIR.get_or_init(|| Mutex::new(resolved.clone()));
        if let Ok(mut guard) = lock.lock() {
            *guard = resolved.clone();
        }

        json!({
            "ok": true,
            "version": ENGINE_VERSION,
            "data_dir": resolved.to_string_lossy()
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_version() -> *mut c_char {
    ffi_guard(|| {
        json!({
            "ok": true,
            "name": "signforge-core",
            "version": ENGINE_VERSION,
            "engine": "isideload+idevice-rustls-ring",
            "default_vpn_ip": DEFAULT_LOOPBACK_VPN_IP
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_validate_pairing_file(pairing_path: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let Some(path_str) = cstr_to_string(pairing_path) else {
            return json!({"ok": false, "error": "pairing_path is null or invalid UTF-8"});
        };
        let res = validate_pairing_file(std::path::Path::new(&path_str));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_check_local_vpn(
    pairing_path: *const c_char,
    device_ip: *const c_char,
) -> *mut c_char {
    ffi_guard(|| {
        let Some(path_str) = cstr_to_string(pairing_path) else {
            return json!({"ok": false, "error": "pairing_path is null"});
        };
        let ip_str = cstr_to_string(device_ip).unwrap_or_else(|| DEFAULT_LOOPBACK_VPN_IP.to_string());
        let rt = ensure_runtime();
        let res = rt.block_on(check_local_vpn(std::path::Path::new(&path_str), &ip_str));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_inspect_device_apps(
    pairing_path: *const c_char,
    device_ip: *const c_char,
) -> *mut c_char {
    ffi_guard(|| {
        let Some(path_str) = cstr_to_string(pairing_path) else {
            return json!({"ok": false, "error": "pairing_path is null"});
        };
        let ip_str = cstr_to_string(device_ip).unwrap_or_else(|| DEFAULT_LOOPBACK_VPN_IP.to_string());
        let rt = ensure_runtime();
        let res = rt.block_on(inspect_device_apps(std::path::Path::new(&path_str), &ip_str));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_start_sideload(request_json: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let Some(raw) = cstr_to_string(request_json) else {
            return json!({"ok": false, "error": "request_json is null"});
        };
        let req: SideloadRequest = match serde_json::from_str(&raw) {
            Ok(r) => r,
            Err(e) => return json!({"ok": false, "error": format!("Invalid request JSON: {e}")}),
        };

        let rt = ensure_runtime();
        let store = job_store();
        let job_id = store.create();
        let data_dir = get_data_dir();

        let store_clone = store.clone();
        let jid_clone = job_id.clone();
        rt.spawn(async move {
            run_sideload_job(store_clone, jid_clone, data_dir, req).await;
        });

        json!({
            "ok": true,
            "job_id": job_id
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_get_job(job_id: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let Some(jid) = cstr_to_string(job_id) else {
            return json!({"ok": false, "error": "job_id is null"});
        };
        let store = job_store();
        match store.get(&jid) {
            Some(snap) => json!({"ok": true, "job": snap}),
            None => json!({"ok": false, "error": "Job not found"}),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_submit_2fa(
    job_id: *const c_char,
    response_json: *const c_char,
) -> *mut c_char {
    ffi_guard(|| {
        let Some(jid) = cstr_to_string(job_id) else {
            return json!({"ok": false, "error": "job_id is null"});
        };
        let Some(raw) = cstr_to_string(response_json) else {
            return json!({"ok": false, "error": "response_json is null"});
        };
        let req: TwoFactorSubmitRequest = match serde_json::from_str(&raw) {
            Ok(r) => r,
            Err(e) => return json!({"ok": false, "error": format!("Invalid 2FA JSON: {e}")}),
        };
        let store = job_store();
        match store.submit_2fa(&jid, req) {
            Ok(()) => json!({"ok": true}),
            Err(e) => json!({"ok": false, "error": e}),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::profile_parser::{parse_mobileprovision_bytes, profile_matches_bundle_id};

    fn read_and_free(ptr: *mut c_char) -> serde_json::Value {
        assert!(!ptr.is_null());
        let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        sf_free_string(ptr);
        serde_json::from_str(&text).unwrap()
    }

    #[test]
    fn test_ffi_init_and_version() {
        let v = read_and_free(sf_version());
        assert_eq!(v["ok"], true);
        assert_eq!(v["name"], "signforge-core");
        assert_eq!(v["default_vpn_ip"], "10.7.0.1");

        let dir = std::env::temp_dir().join(format!("sf_core_test_{}", uuid::Uuid::new_v4()));
        let dir_c = CString::new(dir.to_string_lossy().as_bytes()).unwrap();
        let init_res = read_and_free(sf_init(dir_c.as_ptr()));
        assert_eq!(init_res["ok"], true);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_mobileprovision_cms_xml_parser() {
        let fake_cms_prefix = b"\x30\x82\x09\x00DER_CMS_WRAPPER";
        let xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AppIDName</key>
    <string>SignForge Mobile</string>
    <key>CreationDate</key>
    <date>2026-12-01T00:00:00Z</date>
    <key>ExpirationDate</key>
    <date>2026-12-08T00:00:00Z</date>
    <key>Entitlements</key>
    <dict>
        <key>application-identifier</key>
        <string>ABCDE12345.com.signforge.mobile.abcde12345</string>
    </dict>
    <key>Name</key>
    <string>iOS Team Provisioning Profile: com.signforge.mobile</string>
    <key>TeamIdentifier</key>
    <array><string>ABCDE12345</string></array>
    <key>TeamName</key>
    <string>Mostafa Elzanaty</string>
    <key>UUID</key>
    <string>11111111-2222-3333-4444-555555555555</string>
</dict>
</plist>"#;
        let fake_cms_suffix = b"CMS_SIGNATURE_TRAILER";

        let mut blob = Vec::new();
        blob.extend_from_slice(fake_cms_prefix);
        blob.extend_from_slice(xml);
        blob.extend_from_slice(fake_cms_suffix);

        let parsed = parse_mobileprovision_bytes(&blob).expect("should parse valid profile");
        assert_eq!(parsed.uuid.as_deref(), Some("11111111-2222-3333-4444-555555555555"));
        assert_eq!(parsed.team_id.as_deref(), Some("ABCDE12345"));
        assert_eq!(
            parsed.bundle_id_pattern.as_deref(),
            Some("com.signforge.mobile.abcde12345")
        );
        assert!(parsed.is_free_7day);
        assert!(profile_matches_bundle_id(
            parsed.bundle_id_pattern.as_deref().unwrap(),
            "com.signforge.mobile.abcde12345"
        ));
        assert!(profile_matches_bundle_id("com.signforge.*", "com.signforge.mobile"));
        assert!(!profile_matches_bundle_id("com.other.app", "com.signforge.mobile"));
    }

    #[test]
    fn test_invalid_pairing_and_job_validation() {
        let missing = CString::new("Z:\\nonexistent_signforge_pairing.mobiledevicepairing").unwrap();
        let res = read_and_free(sf_validate_pairing_file(missing.as_ptr()));
        assert_eq!(res["ok"], false);
        assert!(res["error"].as_str().unwrap().contains("Cannot read pairing file"));

        let bad_req = CString::new(r#"{"ipa_path":"missing.ipa","pairing_path":"missing.plist","apple_id":"bad","apple_password":""}"#).unwrap();
        let start = read_and_free(sf_start_sideload(bad_req.as_ptr()));
        assert_eq!(start["ok"], true);
        let jid = CString::new(start["job_id"].as_str().unwrap()).unwrap();
        // Give tokio task a tiny moment to fail cleanly on missing IPA
        std::thread::sleep(std::time::Duration::from_millis(80));
        let snap = read_and_free(sf_get_job(jid.as_ptr()));
        assert_eq!(snap["ok"], true);
        assert_eq!(snap["job"]["status"], "failed");
        assert!(snap["job"]["error"].as_str().unwrap().contains("IPA file not found"));
    }
}
