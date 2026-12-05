// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

pub mod device_ops;
pub mod ipa_inspector;
pub mod jit;
pub mod jobs;
pub mod macho_injector;
pub mod profile_parser;

use crate::device_ops::{DEFAULT_LOOPBACK_VPN_IP, check_local_vpn, inspect_device_apps};
use crate::ipa_inspector::{
    PatchIpaRequest, inspect_ipa, patch_ipa, probe_anisette_servers, uncrush_png_file_to_b64,
};
use crate::jit::enable_jit_on_device;
use crate::jobs::{
    JobStore, SideloadRequest, TwoFactorSubmitRequest, clear_spd_cache, run_sideload_job,
};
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
            .worker_threads(4)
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

fn cstr_optional(ptr: *const c_char, name: &str) -> Result<Option<String>, String> {
    if ptr.is_null() {
        return Ok(None);
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map(|s| Some(s.to_string()))
        .map_err(|_| format!("{name} is not valid UTF-8"))
}

fn cstr_required(ptr: *const c_char, name: &str) -> Result<String, String> {
    match cstr_optional(ptr, name)? {
        Some(s) => Ok(s),
        None => Err(format!("{name} is null")),
    }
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
        let resolved = match cstr_optional(data_dir, "data_dir") {
            Ok(Some(s)) if !s.trim().is_empty() => PathBuf::from(s),
            Ok(_) => std::env::temp_dir().join("signforge_mobile"),
            Err(e) => return json!({"ok": false, "error": e}),
        };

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
            "engine": "isideload+idevice-rustls-ring+ipa-studio",
            "default_vpn_ip": DEFAULT_LOOPBACK_VPN_IP
        })
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_validate_pairing_file(pairing_path: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let path_str = match cstr_required(pairing_path, "pairing_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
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
        let path_str = match cstr_required(pairing_path, "pairing_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let ip_str = match cstr_optional(device_ip, "device_ip") {
            Ok(opt) => opt.unwrap_or_else(|| DEFAULT_LOOPBACK_VPN_IP.to_string()),
            Err(e) => return json!({"ok": false, "error": e}),
        };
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
        let path_str = match cstr_required(pairing_path, "pairing_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let ip_str = match cstr_optional(device_ip, "device_ip") {
            Ok(opt) => opt.unwrap_or_else(|| DEFAULT_LOOPBACK_VPN_IP.to_string()),
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let rt = ensure_runtime();
        let res = rt.block_on(inspect_device_apps(std::path::Path::new(&path_str), &ip_str));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_inspect_ipa(ipa_path: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let path_str = match cstr_required(ipa_path, "ipa_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let res = inspect_ipa(std::path::Path::new(&path_str));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_patch_ipa(request_json: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let raw = match cstr_required(request_json, "request_json") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let req: PatchIpaRequest = match serde_json::from_str(&raw) {
            Ok(r) => r,
            Err(e) => return json!({"ok": false, "error": format!("Invalid patch request JSON: {e}")}),
        };
        let res = patch_ipa(&req);
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_uncrush_png_file(png_path: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let path_str = match cstr_required(png_path, "png_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        match uncrush_png_file_to_b64(std::path::Path::new(&path_str)) {
            Ok(b64) => json!({"ok": true, "png_b64": b64}),
            Err(e) => json!({"ok": false, "error": e}),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_probe_anisette(urls_json: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let raw = match cstr_required(urls_json, "urls_json") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let urls: Vec<String> = match serde_json::from_str(&raw) {
            Ok(u) => u,
            Err(e) => return json!({"ok": false, "error": format!("Invalid urls JSON: {e}")}),
        };
        let rt = ensure_runtime();
        let results = rt.block_on(probe_anisette_servers(urls));
        json!({"ok": true, "servers": results})
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_start_sideload(request_json: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let raw = match cstr_required(request_json, "request_json") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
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
        let rt_handle = rt.handle().clone();
        rt.spawn(async move {
            let worker_store = store_clone.clone();
            let worker_jid = jid_clone.clone();
            let worker = rt_handle.spawn(async move {
                run_sideload_job(worker_store, worker_jid, data_dir, req).await;
            });
            if let Err(join_err) = worker.await {
                let reason = if join_err.is_panic() {
                    "Unexpected panic inside on-device signing worker".to_string()
                } else {
                    "On-device signing worker was cancelled".to_string()
                };
                store_clone.fail(&jid_clone, reason);
            }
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
        let jid = match cstr_required(job_id, "job_id") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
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
        let jid = match cstr_required(job_id, "job_id") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let raw = match cstr_required(response_json, "response_json") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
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
pub extern "C" fn sf_cancel_job(job_id: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let jid = match cstr_required(job_id, "job_id") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let store = job_store();
        match store.cancel(&jid) {
            Ok(()) => json!({"ok": true}),
            Err(e) => json!({"ok": false, "error": e}),
        }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_clear_credentials_cache(apple_id: *const c_char) -> *mut c_char {
    ffi_guard(|| {
        let target_id = match cstr_optional(apple_id, "apple_id") {
            Ok(opt) => opt,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let removed = clear_spd_cache(&get_data_dir(), target_id.as_deref());
        json!({"ok": true, "removed": removed})
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sf_enable_jit(
    pairing_path: *const c_char,
    device_ip: *const c_char,
    bundle_id: *const c_char,
) -> *mut c_char {
    ffi_guard(|| {
        let path_str = match cstr_required(pairing_path, "pairing_path") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let bid = match cstr_required(bundle_id, "bundle_id") {
            Ok(s) => s,
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let ip_str = match cstr_optional(device_ip, "device_ip") {
            Ok(opt) => opt.unwrap_or_else(|| DEFAULT_LOOPBACK_VPN_IP.to_string()),
            Err(e) => return json!({"ok": false, "error": e}),
        };
        let rt = ensure_runtime();
        let res = rt.block_on(enable_jit_on_device(std::path::Path::new(&path_str), &ip_str, &bid));
        serde_json::to_value(res).unwrap_or_else(|e| json!({"ok": false, "error": e.to_string()}))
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
    use crate::ipa_inspector::{PatchIpaRequest, inspect_ipa, patch_ipa, uncrush_cgbi_png};
    use crate::profile_parser::{parse_mobileprovision_bytes, profile_matches_bundle_id};
    use flate2::{Compression, write::DeflateEncoder};
    use std::io::Write;
    use zip::ZipWriter;
    use zip::write::SimpleFileOptions;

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
    <string>SignForge Test Team</string>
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
        std::thread::sleep(std::time::Duration::from_millis(80));
        let snap = read_and_free(sf_get_job(jid.as_ptr()));
        assert_eq!(snap["ok"], true);
        assert_eq!(snap["job"]["status"], "failed");
        assert!(snap["job"]["error"].as_str().unwrap().contains("IPA file not found"));
    }

    #[test]
    fn test_cgbi_uncrusher_and_on_device_ipa_inspector_and_patcher() {
        // 1. Build a 1x1 Apple CgBI PNG (BGRA premultiplied: B=10, G=20, R=200, A=255)
        let mut cgbi = Vec::new();
        cgbi.extend_from_slice(b"\x89PNG\r\n\x1a\n");
        let add_chunk = |out: &mut Vec<u8>, tag: &[u8; 4], data: &[u8]| {
            out.extend_from_slice(&(data.len() as u32).to_be_bytes());
            out.extend_from_slice(tag);
            out.extend_from_slice(data);
            let mut h = crc32fast::Hasher::new();
            h.update(tag);
            h.update(data);
            out.extend_from_slice(&h.finalize().to_be_bytes());
        };
        add_chunk(&mut cgbi, b"CgBI", &[0x50, 0x00, 0x20, 0x06]);
        let ihdr = [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0];
        add_chunk(&mut cgbi, b"IHDR", &ihdr);
        let mut raw_def = DeflateEncoder::new(Vec::new(), Compression::default());
        raw_def.write_all(&[0, 10, 20, 200, 255]).unwrap();
        let idat = raw_def.finish().unwrap();
        add_chunk(&mut cgbi, b"IDAT", &idat);
        add_chunk(&mut cgbi, b"IEND", &[]);

        let uncrushed = uncrush_cgbi_png(&cgbi).expect("should uncrush CgBI PNG");
        assert!(uncrushed.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert!(!uncrushed.windows(4).any(|w| w == b"CgBI"));

        // 2. Build a synthetic IPA with arm64 Mach-O, PlugIn, Watch, and CgBI icon
        let dir = std::env::temp_dir().join(format!("sf_ipa_test_{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let src_ipa = dir.join("sample.ipa");
        let patched_ipa = dir.join("cloned.ipa");

        {
            let fp = std::fs::File::create(&src_ipa).unwrap();
            let mut zw = ZipWriter::new(fp);
            let opts = SimpleFileOptions::default();
            let info_xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDisplayName</key><string>DemoApp</string>
  <key>CFBundleIdentifier</key><string>com.example.demo</string>
  <key>CFBundleShortVersionString</key><string>2.1.0</string>
  <key>CFBundleExecutable</key><string>DemoApp</string>
  <key>MinimumOSVersion</key><string>15.0</string>
  <key>UISupportedDevices</key><array><string>iPhone16,1</string></array>
</dict></plist>"#;
            zw.start_file("Payload/DemoApp.app/Info.plist", opts).unwrap();
            zw.write_all(info_xml).unwrap();
            // 64-bit arm64 Mach-O header
            let mut macho = Vec::new();
            macho.extend_from_slice(&0xFEED_FACFu32.to_le_bytes());
            macho.extend_from_slice(&0x0100_000Cu32.to_le_bytes());
            macho.extend_from_slice(&0u32.to_le_bytes());
            macho.extend_from_slice(&2u32.to_le_bytes());
            zw.start_file("Payload/DemoApp.app/DemoApp", opts).unwrap();
            zw.write_all(&macho).unwrap();
            zw.start_file("Payload/DemoApp.app/AppIcon60x60@3x.png", opts).unwrap();
            zw.write_all(&uncrushed).unwrap();
            zw.start_file("Payload/DemoApp.app/PlugIns/Widget.appex/Info.plist", opts).unwrap();
            zw.write_all(b"<plist/>").unwrap();
            zw.start_file("Payload/DemoApp.app/Watch/Companion.app/Info.plist", opts).unwrap();
            zw.write_all(b"<plist/>").unwrap();
            zw.finish().unwrap();
        }

        let inspected = inspect_ipa(&src_ipa);
        assert!(inspected.ok);
        assert_eq!(inspected.display_name.as_deref(), Some("DemoApp"));
        assert_eq!(inspected.bundle_id.as_deref(), Some("com.example.demo"));
        assert_eq!(inspected.architectures, vec!["arm64".to_string()]);
        assert_eq!(inspected.app_extensions_count, 1);
        assert!(inspected.has_watch_app);
        assert_eq!(inspected.estimated_app_ids_needed, 3);
        assert!(inspected.icon_b64.is_some());

        // 3. Patch & clone the IPA on-device
        let p_res = patch_ipa(&PatchIpaRequest {
            source_path: src_ipa.to_string_lossy().into_owned(),
            output_path: patched_ipa.to_string_lossy().into_owned(),
            display_name: Some("Demo Clone".to_string()),
            bundle_id: Some("com.example.demo.clone2".to_string()),
            version: Some("9.9.9".to_string()),
            minimum_os_version: Some("14.0".to_string()),
            enable_file_sharing: true,
            remove_supported_devices: true,
            strip_plugins: true,
            strip_watch: true,
            inject_tweak_paths: Vec::new(),
        });
        assert!(p_res.ok, "patch failed: {:?}", p_res.error);
        assert!(p_res.applied_patches.len() >= 6);

        let cloned_meta = inspect_ipa(&patched_ipa);
        assert!(cloned_meta.ok);
        assert_eq!(cloned_meta.display_name.as_deref(), Some("Demo Clone"));
        assert_eq!(cloned_meta.bundle_id.as_deref(), Some("com.example.demo.clone2"));
        assert_eq!(cloned_meta.version.as_deref(), Some("9.9.9"));
        assert_eq!(cloned_meta.minimum_os_version.as_deref(), Some("14.0"));
        assert!(cloned_meta.file_sharing_enabled);
        assert_eq!(cloned_meta.app_extensions_count, 0);
        assert!(!cloned_meta.has_watch_app);
        assert_eq!(cloned_meta.estimated_app_ids_needed, 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_v140_entitlements_2fa_cancel_and_spd_cache() {
        use crate::jobs::{TwoFactorChallengeDto, expand_entitlements_for_bundle};

        // 1. Keychain access group wildcard expansion (PC <-> Mobile 1:1 parity)
        let mut raw = plist::Dictionary::new();
        raw.insert(
            "application-identifier".to_string(),
            plist::Value::String("TEAM123456.*".to_string()),
        );
        raw.insert(
            "keychain-access-groups".to_string(),
            plist::Value::Array(vec![plist::Value::String("TEAM123456.*".to_string())]),
        );

        let normal_ent = expand_entitlements_for_bundle(&raw, "TEAM123456", "com.demo.app.team123456", false);
        assert_eq!(
            normal_ent.get("application-identifier").and_then(|v| v.as_string()),
            Some("TEAM123456.com.demo.app.team123456")
        );
        let normal_kag: Vec<&str> = normal_ent
            .get("keychain-access-groups")
            .and_then(|v| v.as_array())
            .unwrap()
            .iter()
            .filter_map(|v| v.as_string())
            .collect();
        assert_eq!(normal_kag, vec!["TEAM123456.com.demo.app.team123456"]);

        // 2. LiveContainer / LiveProcess 128 shared keychain groups
        let lc_ent = expand_entitlements_for_bundle(&raw, "TEAM123456", "com.signforge.allinone.team123456.LiveProcess", true);
        let lc_kag = lc_ent
            .get("keychain-access-groups")
            .and_then(|v| v.as_array())
            .unwrap();
        assert_eq!(lc_kag.len(), 128);
        assert_eq!(lc_kag[0].as_string(), Some("TEAM123456.com.kdt.livecontainer.shared"));
        assert_eq!(lc_kag[127].as_string(), Some("TEAM123456.com.kdt.livecontainer.shared.127"));

        // 3. submit_2fa validates BEFORE consuming pending_2fa_tx
        let store = JobStore::default();
        let jid = store.create();
        let (tx, mut rx) = tokio::sync::oneshot::channel();
        store.set_awaiting_2fa(
            &jid,
            TwoFactorChallengeDto {
                last_error: None,
                unknown: false,
                sms: false,
                selected_number_id: None,
                numbers: Vec::new(),
            },
            tx,
        );
        // Empty code must fail WITHOUT consuming pending_2fa_tx
        let err = store.submit_2fa(
            &jid,
            TwoFactorSubmitRequest {
                action: "code".to_string(),
                code: "   ".to_string(),
                phone_id: None,
            },
        );
        assert!(err.is_err());
        assert_eq!(store.get(&jid).unwrap().status, "awaiting_2fa");
        // Subsequent valid code MUST succeed!
        let ok = store.submit_2fa(
            &jid,
            TwoFactorSubmitRequest {
                action: "code".to_string(),
                code: "123456".to_string(),
                phone_id: None,
            },
        );
        assert!(ok.is_ok());
        assert!(rx.try_recv().is_ok());

        // 4. Job cancellation cleanly unblocks pending 2FA
        let jid2 = store.create();
        let (tx2, mut rx2) = tokio::sync::oneshot::channel();
        store.set_awaiting_2fa(
            &jid2,
            TwoFactorChallengeDto {
                last_error: None,
                unknown: false,
                sms: false,
                selected_number_id: None,
                numbers: Vec::new(),
            },
            tx2,
        );
        assert!(store.cancel(&jid2).is_ok());
        assert_eq!(store.get(&jid2).unwrap().stage, "cancelled");
        assert!(matches!(rx2.try_recv(), Ok(None)));

        // 5. SPD cache clear FFI works safely
        let tmp = std::env::temp_dir().join(format!("sf_spd_test_{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&tmp).unwrap();
        std::fs::write(tmp.join("apple_spd_0123456789abcdef.plist"), b"dummy").unwrap();
        let dir_c = CString::new(tmp.to_string_lossy().as_bytes()).unwrap();
        let _ = read_and_free(sf_init(dir_c.as_ptr()));
        let cleared = read_and_free(sf_clear_credentials_cache(std::ptr::null()));
        assert_eq!(cleared["ok"], true);
        assert_eq!(cleared["removed"], 1);
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn test_v210_pairing_validation_and_symlink_zip_slip_guard() {
        // 1. Valid pairing plist with PEM certs (DER-decoded by idevice rustls) + PEM private key
        let pem_cert = b"-----BEGIN CERTIFICATE-----\nMAMCAQA=\n-----END CERTIFICATE-----\n";
        let pem_key = b"-----BEGIN PRIVATE KEY-----\nMAMCAQA=\n-----END PRIVATE KEY-----\n";
        let mut dict = plist::Dictionary::new();
        dict.insert("DeviceCertificate".to_string(), plist::Value::Data(pem_cert.to_vec()));
        dict.insert("HostCertificate".to_string(), plist::Value::Data(pem_cert.to_vec()));
        dict.insert("RootCertificate".to_string(), plist::Value::Data(pem_cert.to_vec()));
        dict.insert("HostPrivateKey".to_string(), plist::Value::Data(pem_key.to_vec()));
        dict.insert("RootPrivateKey".to_string(), plist::Value::Data(pem_key.to_vec()));
        dict.insert("HostID".to_string(), plist::Value::String("TEST-HOST-ID".to_string()));
        dict.insert("SystemBUID".to_string(), plist::Value::String("TEST-SYSTEM-BUID".to_string()));
        dict.insert("WiFiMACAddress".to_string(), plist::Value::String("00:11:22:33:44:55".to_string()));
        dict.insert("UDID".to_string(), plist::Value::String("00000000-0000000000000000".to_string()));

        let tmp = std::env::temp_dir().join(format!("sf_v210_test_{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&tmp).unwrap();
        let valid_pair = tmp.join("valid.mobiledevicepairing");
        plist::Value::Dictionary(dict.clone()).to_file_xml(&valid_pair).unwrap();

        let p_c = CString::new(valid_pair.to_string_lossy().as_bytes()).unwrap();
        let res = read_and_free(sf_validate_pairing_file(p_c.as_ptr()));
        assert_eq!(res["ok"], true, "valid pairing file must pass validation: {res}");
        assert_eq!(res["host_id"], "TEST-HOST-ID");

        // Corrupted private key must fail cleanly
        dict.insert("HostPrivateKey".to_string(), plist::Value::Data(b"not-a-pem-key".to_vec()));
        let bad_pair = tmp.join("bad_key.mobiledevicepairing");
        plist::Value::Dictionary(dict).to_file_xml(&bad_pair).unwrap();
        let bad_c = CString::new(bad_pair.to_string_lossy().as_bytes()).unwrap();
        let bad_res = read_and_free(sf_validate_pairing_file(bad_c.as_ptr()));
        assert_eq!(bad_res["ok"], false);

        // 2. Relative `..` symlink escaping dest_dir must be rejected by extract_ipa_safely
        let evil_ipa = tmp.join("evil_symlink.ipa");
        {
            let fp = std::fs::File::create(&evil_ipa).unwrap();
            let mut zw = ZipWriter::new(fp);
            zw.add_symlink(
                "Payload/Evil.app/escape",
                "../../../../etc/passwd",
                SimpleFileOptions::default(),
            )
            .unwrap();
            zw.finish().unwrap();
        }
        let extract_dir = tmp.join("out");
        std::fs::create_dir_all(&extract_dir).unwrap();
        let ext_err = crate::jobs::extract_ipa_safely(&evil_ipa, &extract_dir).unwrap_err();
        assert!(ext_err.contains("traversal"), "unexpected error: {ext_err}");

        // 3. Cancelled JobStore entries ignore subsequent update/fail writes
        let store = JobStore::default();
        let jid = store.create();
        store.cancel(&jid).unwrap();
        store.update(&jid, Some("install"), Some(90), Some("late log".to_string()));
        store.fail(&jid, "late error".to_string());
        let snap = store.get(&jid).unwrap();
        assert_eq!(snap.stage, "cancelled");
        assert_eq!(snap.error.as_deref(), Some("Job cancelled by user"));

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
