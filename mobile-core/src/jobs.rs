// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

use crate::device_ops::{
    DEFAULT_LOOPBACK_VPN_IP, build_tcp_provider, check_local_vpn, format_idevice_error,
    start_heartbeat_guard,
};
use apple_codesign_quick::{
    BundleSigningSettings, ProvisioningProfile, RustCryptoCmsSigner, sign_bundle,
};
use chrono::Utc;
use idevice::{
    IdeviceError, IdeviceService,
    afc::{
        AfcClient,
        errors::AfcError,
        opcode::{AfcFopenMode, LinkType},
    },
    installation_proxy::InstallationProxyClient,
    provider::TcpProvider,
};
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{
        AppleAccount, TrustedNumber, TwoFactorCallbackParams, TwoFactorCallbackResponse,
    },
    dev::{
        app_groups::{AppGroup, AppGroupsApi},
        app_ids::{AppId, AppIdsApi, Profile},
        certificates::DevelopmentCertificate,
        developer_session::DeveloperSession,
        devices::DevicesApi,
        teams::{DeveloperTeam, TeamsApi},
    },
    sideload::{
        application::{Application, SpecialApp},
        builder::MaxCertsBehavior,
        cert_identity::CertificateIdentity,
    },
    util::{
        callbacks::MaxCertsCallbackBox,
        device::IdeviceInfo,
        fs_storage::FsStorage,
    },
};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use tokio::sync::{Notify, oneshot};
use uuid::Uuid;
use x509_cert::der::Encode;
use zip::ZipArchive;

pub const DEFAULT_ANISETTE_URL: &str = "https://ani.jkcoxson.com";
const TWO_FACTOR_TIMEOUT_SECS: u64 = 300;
const MAX_EXTRACT_ENTRIES: usize = 50_000;
const MAX_EXTRACT_TOTAL_BYTES: u64 = 4 * 1024 * 1024 * 1024; // 4 GiB safety cap

static SIDELOAD_LOCK: OnceLock<tokio::sync::Mutex<()>> = OnceLock::new();

fn sideload_mutex() -> &'static tokio::sync::Mutex<()> {
    SIDELOAD_LOCK.get_or_init(|| tokio::sync::Mutex::new(()))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SideloadRequest {
    pub ipa_path: String,
    pub pairing_path: String,
    #[serde(default)]
    pub device_ip: String,
    pub apple_id: String,
    pub apple_password: String,
    #[serde(default)]
    pub anisette_url: String,
    #[serde(default)]
    pub anisette_serial: String,
    #[serde(default)]
    pub increased_memory_limit: bool,
    #[serde(default)]
    pub machine_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TwoFactorChallengeDto {
    pub last_error: Option<String>,
    pub unknown: bool,
    pub sms: bool,
    pub selected_number_id: Option<u32>,
    pub numbers: Vec<TrustedNumber>,
}

impl From<TwoFactorCallbackParams> for TwoFactorChallengeDto {
    fn from(p: TwoFactorCallbackParams) -> Self {
        Self {
            last_error: p.last_error,
            unknown: p.unknown,
            sms: p.sms,
            selected_number_id: p.selected_number_id,
            numbers: p.numbers,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TwoFactorSubmitRequest {
    /// "code" | "sms" | "device" | "resend" | "cancel"
    pub action: String,
    #[serde(default)]
    pub code: String,
    pub phone_id: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JobSnapshot {
    pub id: String,
    pub status: String, // "running" | "awaiting_2fa" | "completed" | "failed"
    pub stage: String,  // "init" | "auth" | "awaiting_2fa" | "provision" | "sign" | "install" | "done" | "cancelled" | "error"
    pub progress: u8,
    pub logs: Vec<String>,
    pub error: Option<String>,
    pub two_factor: Option<TwoFactorChallengeDto>,
    pub updated_at: String,
}

struct JobEntry {
    snapshot: JobSnapshot,
    pending_2fa_tx: Option<oneshot::Sender<Option<TwoFactorCallbackResponse>>>,
    cancel_flag: Arc<AtomicBool>,
    cancel_notify: Arc<Notify>,
}

#[derive(Default)]
pub struct JobStore {
    jobs: Mutex<HashMap<String, JobEntry>>,
}

impl JobStore {
    pub fn create(&self) -> String {
        let id = Uuid::new_v4().to_string();
        let entry = JobEntry {
            snapshot: JobSnapshot {
                id: id.clone(),
                status: "running".to_string(),
                stage: "init".to_string(),
                progress: 2,
                logs: vec!["Queued on-device Zero-PC sideload job".to_string()],
                error: None,
                two_factor: None,
                updated_at: Utc::now().to_rfc3339(),
            },
            pending_2fa_tx: None,
            cancel_flag: Arc::new(AtomicBool::new(false)),
            cancel_notify: Arc::new(Notify::new()),
        };
        if let Ok(mut map) = self.jobs.lock() {
            // Keep at most 40 recent jobs in memory
            if map.len() > 40 {
                if let Some(oldest_key) = map
                    .iter()
                    .filter(|(_, v)| v.snapshot.status == "completed" || v.snapshot.status == "failed")
                    .min_by_key(|(_, v)| v.snapshot.updated_at.clone())
                    .map(|(k, _)| k.clone())
                {
                    map.remove(&oldest_key);
                }
            }
            map.insert(id.clone(), entry);
        }
        id
    }

    pub fn update(&self, id: &str, stage: Option<&str>, progress: Option<u8>, log_line: Option<String>) {
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
                if entry.cancel_flag.load(Ordering::SeqCst) {
                    return;
                }
                if let Some(s) = stage {
                    entry.snapshot.stage = s.to_string();
                }
                if let Some(p) = progress {
                    entry.snapshot.progress = p.min(100);
                }
                if let Some(line) = log_line {
                    entry.snapshot.logs.push(line);
                    if entry.snapshot.logs.len() > 200 {
                        let excess = entry.snapshot.logs.len() - 200;
                        entry.snapshot.logs.drain(0..excess);
                    }
                }
                entry.snapshot.updated_at = Utc::now().to_rfc3339();
            }
        }
    }

    pub fn set_awaiting_2fa(
        &self,
        id: &str,
        challenge: TwoFactorChallengeDto,
        tx: oneshot::Sender<Option<TwoFactorCallbackResponse>>,
    ) {
        let mut rejected_tx: Option<oneshot::Sender<Option<TwoFactorCallbackResponse>>> = None;
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
                if entry.cancel_flag.load(Ordering::SeqCst) {
                    rejected_tx = Some(tx);
                } else {
                    entry.snapshot.status = "awaiting_2fa".to_string();
                    entry.snapshot.stage = "awaiting_2fa".to_string();
                    entry.snapshot.two_factor = Some(challenge);
                    entry
                        .snapshot
                        .logs
                        .push("Apple requested Two-Factor Authentication verification".to_string());
                    entry.snapshot.updated_at = Utc::now().to_rfc3339();
                    entry.pending_2fa_tx = Some(tx);
                }
            }
        }
        if let Some(tx) = rejected_tx {
            let _ = tx.send(None);
        }
    }

    pub fn submit_2fa(&self, id: &str, req: TwoFactorSubmitRequest) -> Result<(), String> {
        // Validate action and code BEFORE consuming pending_2fa_tx so an accidental empty
        // submission never kills the active 2FA prompt!
        let response = match req.action.trim().to_lowercase().as_str() {
            "cancel" => None,
            "resend" => Some(TwoFactorCallbackResponse::ResendCode),
            "device" => Some(TwoFactorCallbackResponse::SendToDevices),
            "sms" => {
                let pid = req.phone_id.unwrap_or(1);
                Some(TwoFactorCallbackResponse::SendSms(pid))
            }
            "code" | "" => {
                let clean = req.code.trim().to_string();
                if clean.is_empty() {
                    return Err("Verification code cannot be empty".to_string());
                }
                Some(TwoFactorCallbackResponse::SubmitCode(clean))
            }
            other => return Err(format!("Unsupported 2FA action: '{other}'")),
        };

        let tx = {
            let mut map = self
                .jobs
                .lock()
                .map_err(|_| "Internal job store lock poisoned".to_string())?;
            let entry = map
                .get_mut(id)
                .ok_or_else(|| format!("Job '{id}' not found"))?;
            let tx = entry
                .pending_2fa_tx
                .take()
                .ok_or_else(|| "Job is not currently awaiting a 2FA response".to_string())?;
            entry.snapshot.status = "running".to_string();
            entry.snapshot.stage = "auth".to_string();
            entry.snapshot.two_factor = None;
            entry.snapshot.updated_at = Utc::now().to_rfc3339();
            tx
        };

        tx.send(response)
            .map_err(|_| "2FA prompt channel already closed".to_string())
    }

    pub fn cancel(&self, id: &str) -> Result<(), String> {
        let pending_tx = {
            let mut map = self
                .jobs
                .lock()
                .map_err(|_| "Internal job store lock poisoned".to_string())?;
            let entry = map
                .get_mut(id)
                .ok_or_else(|| format!("Job '{id}' not found"))?;
            if entry.snapshot.status == "completed" || entry.snapshot.status == "failed" {
                return Ok(());
            }
            entry.cancel_flag.store(true, Ordering::SeqCst);
            entry.cancel_notify.notify_waiters();
            entry.snapshot.status = "failed".to_string();
            entry.snapshot.stage = "cancelled".to_string();
            entry.snapshot.two_factor = None;
            entry.snapshot.error = Some("Job cancelled by user".to_string());
            entry
                .snapshot
                .logs
                .push("Cancellation requested by user".to_string());
            entry.snapshot.updated_at = Utc::now().to_rfc3339();
            entry.pending_2fa_tx.take()
        };
        if let Some(tx) = pending_tx {
            let _ = tx.send(None);
        }
        Ok(())
    }

    pub fn is_cancelled(&self, id: &str) -> bool {
        self.jobs
            .lock()
            .ok()
            .and_then(|map| map.get(id).map(|e| e.cancel_flag.load(Ordering::SeqCst)))
            .unwrap_or(false)
    }

    pub fn cancel_handles(&self, id: &str) -> Option<(Arc<AtomicBool>, Arc<Notify>)> {
        self.jobs.lock().ok().and_then(|map| {
            map.get(id)
                .map(|e| (e.cancel_flag.clone(), e.cancel_notify.clone()))
        })
    }

    pub fn complete(&self, id: &str, msg: String) {
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
                if entry.cancel_flag.load(Ordering::SeqCst) {
                    return;
                }
                entry.snapshot.status = "completed".to_string();
                entry.snapshot.stage = "done".to_string();
                entry.snapshot.progress = 100;
                entry.snapshot.two_factor = None;
                entry.snapshot.error = None;
                entry.snapshot.logs.push(msg);
                entry.snapshot.updated_at = Utc::now().to_rfc3339();
                entry.pending_2fa_tx = None;
            }
        }
    }

    pub fn fail(&self, id: &str, err: String) {
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
                if entry.cancel_flag.load(Ordering::SeqCst) || entry.snapshot.stage == "cancelled" {
                    return;
                }
                entry.snapshot.status = "failed".to_string();
                entry.snapshot.stage = "error".to_string();
                entry.snapshot.two_factor = None;
                entry.snapshot.error = Some(err.clone());
                entry.snapshot.logs.push(format!("Error: {err}"));
                entry.snapshot.updated_at = Utc::now().to_rfc3339();
                entry.pending_2fa_tx = None;
            }
        }
    }

    pub fn get(&self, id: &str) -> Option<JobSnapshot> {
        self.jobs
            .lock()
            .ok()
            .and_then(|map| map.get(id).map(|e| e.snapshot.clone()))
    }
}

fn apple_spd_cache_path(data_dir: &Path, apple_id: &str) -> PathBuf {
    let mut hash: u64 = 14695981039346656037;
    for b in apple_id.trim().to_ascii_lowercase().as_bytes() {
        hash ^= u64::from(*b);
        hash = hash.wrapping_mul(1099511628211);
    }
    data_dir.join(format!("apple_spd_{hash:016x}.plist"))
}

fn load_cached_spd(path: &Path) -> Option<plist::Dictionary> {
    let bytes = std::fs::read(path).ok()?;
    plist::from_bytes::<plist::Dictionary>(&bytes).ok()
}

fn save_cached_spd(path: &Path, spd: &plist::Dictionary) {
    let mut buf = Vec::new();
    if plist::to_writer_binary(&mut buf, spd).is_err() {
        return;
    }
    let tmp = path.with_file_name(format!(".spd_{}.tmp", Uuid::new_v4().simple()));
    let write_res = {
        let mut opts = std::fs::OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        opts.open(&tmp)
            .and_then(|mut f| std::io::Write::write_all(&mut f, &buf))
    };
    if write_res.is_ok() {
        if std::fs::rename(&tmp, path).is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
    } else {
        let _ = std::fs::remove_file(&tmp);
    }
}

/// Clear cached Apple GrandSlam SPD session file(s) from the data directory.
pub fn clear_spd_cache(data_dir: &Path, apple_id: Option<&str>) -> usize {
    let mut removed = 0usize;
    if let Some(id) = apple_id.map(str::trim).filter(|s| !s.is_empty()) {
        let p = apple_spd_cache_path(data_dir, id);
        if p.is_file() && std::fs::remove_file(&p).is_ok() {
            removed += 1;
        }
        return removed;
    }
    if let Ok(entries) = std::fs::read_dir(data_dir) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name_s = name.to_string_lossy();
            if name_s.starts_with("apple_spd_") && name_s.ends_with(".plist") {
                if std::fs::remove_file(entry.path()).is_ok() {
                    removed += 1;
                }
            }
        }
    }
    removed
}

fn redact_apple_id(apple_id: &str) -> String {
    if let Some((user, domain)) = apple_id.split_once('@') {
        let visible: String = user.chars().take(2).collect();
        format!("{visible}***@{domain}")
    } else {
        "***".to_string()
    }
}

fn validate_apple_id(raw: &str) -> Result<String, String> {
    let clean = raw.trim().to_ascii_lowercase();
    if clean.is_empty()
        || !clean.is_ascii()
        || clean.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return Err("Apple ID must be a valid ASCII email address without spaces".to_string());
    }
    let Some((local, domain)) = clean.split_once('@') else {
        return Err("A valid Apple ID email is required for on-device Zero-PC signing".to_string());
    };
    if local.is_empty() || domain.is_empty() || !domain.contains('.') || domain.contains('@') {
        return Err("A valid Apple ID email is required for on-device Zero-PC signing".to_string());
    }
    Ok(clean)
}

/// Expand wildcard entitlements (`application-identifier`, `keychain-access-groups`) to match
/// SignForge PC's `cert_manager.py:extract_entitlements_xml` 1:1 so Keychain sessions and
/// LiveContainer shared slots stay 100% consistent across PC <-> Mobile renewals!
pub fn expand_entitlements_for_bundle(
    raw_entitlements: &plist::Dictionary,
    team_id: &str,
    bundle_id: &str,
    is_livecontainer_bundle: bool,
) -> plist::Dictionary {
    let mut ent = raw_entitlements.clone();
    let expected_full = if !team_id.is_empty() && !bundle_id.is_empty() {
        format!("{team_id}.{bundle_id}")
    } else {
        bundle_id.to_string()
    };

    if !expected_full.is_empty() {
        let app_id = ent
            .get("application-identifier")
            .and_then(|v| v.as_string())
            .unwrap_or("")
            .to_string();
        if app_id.is_empty() || app_id == "*" || app_id.ends_with(".*") {
            ent.insert(
                "application-identifier".to_string(),
                plist::Value::String(expected_full.clone()),
            );
        }
    }

    if is_livecontainer_bundle && !team_id.is_empty() {
        let mut lc_groups = Vec::with_capacity(128);
        lc_groups.push(plist::Value::String(format!(
            "{team_id}.com.kdt.livecontainer.shared"
        )));
        for n in 1..128 {
            lc_groups.push(plist::Value::String(format!(
                "{team_id}.com.kdt.livecontainer.shared.{n}"
            )));
        }
        ent.insert(
            "keychain-access-groups".to_string(),
            plist::Value::Array(lc_groups),
        );
    } else if !expected_full.is_empty() {
        if let Some(orig_kag) = ent.get("keychain-access-groups").and_then(|v| v.as_array()) {
            let expanded: Vec<plist::Value> = orig_kag
                .iter()
                .filter_map(|v| v.as_string())
                .map(|entry| {
                    if entry == "*" {
                        plist::Value::String(expected_full.clone())
                    } else if let Some(prefix) = entry.strip_suffix('*') {
                        if expected_full.starts_with(prefix) {
                            plist::Value::String(expected_full.clone())
                        } else {
                            plist::Value::String(entry.to_string())
                        }
                    } else {
                        plist::Value::String(entry.to_string())
                    }
                })
                .collect();
            ent.insert(
                "keychain-access-groups".to_string(),
                plist::Value::Array(expanded),
            );
        }
    }

    if !team_id.is_empty() && !ent.contains_key("com.apple.developer.team-identifier") {
        ent.insert(
            "com.apple.developer.team-identifier".to_string(),
            plist::Value::String(team_id.to_string()),
        );
    }

    ent
}

fn profile_contains_certificate(raw_profile: &[u8], cert_der: &[u8]) -> bool {
    let Ok(parsed) = ProvisioningProfile::parse(raw_profile) else {
        return false;
    };
    let Some(dev_certs) = parsed
        .plist()
        .get("DeveloperCertificates")
        .and_then(|v| v.as_array())
    else {
        return false;
    };
    dev_certs
        .iter()
        .filter_map(|v| v.as_data())
        .any(|d| d == cert_der)
}

async fn download_verified_profile(
    dev_session: &mut DeveloperSession,
    team: &DeveloperTeam,
    app_id: &AppId,
    cert_der: &[u8],
) -> Result<Profile, String> {
    let mut profile = dev_session
        .download_team_provisioning_profile(team, app_id, None)
        .await
        .map_err(|e| format!("Failed to download provisioning profile for '{}': {e}", app_id.identifier))?;

    if !cert_der.is_empty()
        && !profile_contains_certificate(profile.encoded_profile.as_ref(), cert_der)
    {
        // Apple Portal occasionally returns a cached profile right after a fresh CSR is issued;
        // pause briefly and re-download once so our active signing certificate is included.
        tokio::time::sleep(Duration::from_millis(1500)).await;
        if let Ok(refreshed) = dev_session
            .download_team_provisioning_profile(team, app_id, None)
            .await
        {
            profile = refreshed;
        }
        if !profile_contains_certificate(profile.encoded_profile.as_ref(), cert_der) {
            return Err(format!(
                "Provisioning profile for '{}' does not include the active signing certificate. Retry in a few seconds.",
                app_id.identifier
            ));
        }
    }
    Ok(profile)
}

/// RAII temporary work directory guard that guarantees cleanup on every exit path.
struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn create(base_dir: &Path, job_id: &str) -> Result<Self, String> {
        let path = base_dir.join("work").join(format!("job_{job_id}"));
        if path.exists() {
            let _ = std::fs::remove_dir_all(&path);
        }
        std::fs::create_dir_all(&path)
            .map_err(|e| format!("Failed creating job workspace: {e}"))?;
        Ok(Self { path })
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

/// Verify that a relative symlink target inside `clean_rel` stays strictly inside `dest_dir`.
fn validate_symlink_target(clean_rel: &Path, raw_target: &str) -> Result<(), String> {
    if raw_target.is_empty() || raw_target.contains('\0') {
        return Err("Empty or NUL symlink target rejected in IPA".to_string());
    }
    let normalized = raw_target.replace('\\', "/");
    if normalized.starts_with('/') {
        return Err(format!("Unsafe absolute symlink rejected in IPA: {raw_target}"));
    }
    let mut depth: Vec<String> = clean_rel
        .parent()
        .map(|p| {
            p.components()
                .filter_map(|c| match c {
                    Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default();

    for comp in Path::new(&normalized).components() {
        match comp {
            Component::CurDir => {}
            Component::Normal(seg) => {
                let s = seg.to_string_lossy();
                if s.contains(':') {
                    return Err(format!("Unsafe symlink target rejected in IPA: {raw_target}"));
                }
                depth.push(s.into_owned());
            }
            Component::ParentDir => {
                if depth.pop().is_none() {
                    return Err(format!(
                        "Symlink path traversal outside IPA bundle rejected: {raw_target}"
                    ));
                }
            }
            Component::RootDir | Component::Prefix(_) => {
                return Err(format!("Unsafe absolute symlink rejected in IPA: {raw_target}"));
            }
        }
    }
    Ok(())
}

/// Ensure no existing ancestor directory between `dest_dir` and `rel_path` is a symlink.
fn ensure_no_symlink_ancestors(dest_dir: &Path, clean_rel: &Path) -> Result<(), String> {
    let mut cursor = dest_dir.to_path_buf();
    for comp in clean_rel.components() {
        if let Component::Normal(seg) = comp {
            cursor.push(seg);
            if let Ok(meta) = std::fs::symlink_metadata(&cursor) {
                if meta.file_type().is_symlink() {
                    return Err(format!(
                        "ZIP extraction refused to traverse symlink '{}'",
                        clean_rel.display()
                    ));
                }
            }
        }
    }
    Ok(())
}

/// Safely extract an IPA into `dest_dir` with Zip-Slip, entry-count, and uncompressed-byte limits,
/// returning the resolved `Payload/*.app` bundle directory.
pub(crate) fn extract_ipa_safely(ipa_path: &Path, dest_dir: &Path) -> Result<PathBuf, String> {
    let file = std::fs::File::open(ipa_path)
        .map_err(|e| format!("Failed to open IPA '{}': {e}", ipa_path.display()))?;
    let mut archive = ZipArchive::new(file)
        .map_err(|e| format!("Invalid IPA zip archive: {e}"))?;

    if archive.len() > MAX_EXTRACT_ENTRIES {
        return Err(format!(
            "IPA contains too many archive entries ({} > {MAX_EXTRACT_ENTRIES})",
            archive.len()
        ));
    }

    let mut total_written: u64 = 0;

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .map_err(|e| format!("Failed reading ZIP entry #{i}: {e}"))?;
        let raw_name = entry.name().replace('\\', "/");
        if raw_name.is_empty()
            || raw_name.starts_with('/')
            || raw_name.starts_with("__MACOSX/")
        {
            continue;
        }

        // Strict Zip Slip validation
        let rel_path = Path::new(&raw_name);
        let mut clean_rel = PathBuf::new();
        for comp in rel_path.components() {
            match comp {
                Component::Normal(seg) => {
                    let s = seg.to_string_lossy();
                    if s.contains(':') {
                        return Err(format!("Unsafe ZIP member rejected: {raw_name}"));
                    }
                    clean_rel.push(seg);
                }
                Component::CurDir => {}
                Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                    return Err(format!("ZIP path traversal blocked: {raw_name}"));
                }
            }
        }
        if clean_rel.as_os_str().is_empty() {
            continue;
        }

        let out_path = dest_dir.join(&clean_rel);

        if entry.is_dir() {
            ensure_no_symlink_ancestors(dest_dir, &clean_rel)?;
            std::fs::create_dir_all(&out_path)
                .map_err(|e| format!("Failed creating directory '{}': {e}", clean_rel.display()))?;
            continue;
        }

        if let Some(parent_rel) = clean_rel.parent() {
            ensure_no_symlink_ancestors(dest_dir, parent_rel)?;
        }
        if let Some(parent) = out_path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("Failed creating parent dir: {e}"))?;
        }

        // Preserve Unix symlinks safely on iOS/macOS/Linux
        let unix_mode = entry.unix_mode().unwrap_or(0o644);
        let is_symlink = (unix_mode & 0o170000) == 0o120000;
        if is_symlink {
            let mut link_bytes = Vec::new();
            entry
                .by_ref()
                .take(4096)
                .read_to_end(&mut link_bytes)
                .map_err(|e| format!("Failed reading symlink entry: {e}"))?;
            let link_target = String::from_utf8_lossy(&link_bytes).into_owned();
            // Reject absolute symlinks or relative `..` symlinks escaping dest_dir
            validate_symlink_target(&clean_rel, &link_target)?;
            #[cfg(unix)]
            {
                let _ = std::fs::remove_file(&out_path);
                std::os::unix::fs::symlink(&link_target, &out_path)
                    .map_err(|e| format!("Failed creating symlink '{}': {e}", clean_rel.display()))?;
            }
            #[cfg(not(unix))]
            {
                std::fs::write(&out_path, link_target.as_bytes())
                    .map_err(|e| format!("Failed writing symlink placeholder: {e}"))?;
            }
            continue;
        }

        ensure_no_symlink_ancestors(dest_dir, &clean_rel)?;
        let mut dst = std::fs::File::create(&out_path)
            .map_err(|e| format!("Failed creating extracted file '{}': {e}", clean_rel.display()))?;
        let mut buf = [0u8; 64 * 1024];
        loop {
            let n = entry
                .read(&mut buf)
                .map_err(|e| format!("Failed decompressing '{}': {e}", clean_rel.display()))?;
            if n == 0 {
                break;
            }
            total_written = total_written.saturating_add(n as u64);
            if total_written > MAX_EXTRACT_TOTAL_BYTES {
                return Err("IPA uncompressed size exceeds safety limit (4 GB)".to_string());
            }
            std::io::Write::write_all(&mut dst, &buf[..n])
                .map_err(|e| format!("Failed writing '{}': {e}", clean_rel.display()))?;
        }

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let perm_bits = unix_mode & 0o777;
            if perm_bits != 0 {
                let _ = std::fs::set_permissions(&out_path, std::fs::Permissions::from_mode(perm_bits));
            }
        }
    }

    let payload_dir = dest_dir.join("Payload");
    let mut app_dirs: Vec<PathBuf> = std::fs::read_dir(&payload_dir)
        .map_err(|_| "IPA archive does not contain a Payload/ directory".to_string())?
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_dir()
                && p.extension().is_some_and(|ext| ext == "app")
                && !p
                    .file_name()
                    .map(|n| n.to_string_lossy().starts_with("._"))
                    .unwrap_or(false)
                && p.join("Info.plist").is_file()
        })
        .collect();
    app_dirs.sort();

    app_dirs
        .into_iter()
        .next()
        .ok_or_else(|| "No valid Payload/*.app bundle found in IPA".to_string())
}

/// Detect whether an extracted `.app` bundle is a LiveContainer / SignForge All-in-One container.
fn is_container_app_bundle(app_dir: &Path) -> bool {
    if let Ok(raw) = std::fs::read(app_dir.join("Info.plist")) {
        if let Ok(plist::Value::Dictionary(dict)) = plist::from_bytes(&raw) {
            if let Some(bid) = dict.get("CFBundleIdentifier").and_then(|v| v.as_string()) {
                if bid.starts_with("com.kdt.livecontainer")
                    || bid.starts_with("com.signforge.allinone")
                {
                    return true;
                }
            }
        }
    }
    let fw_dir = app_dir.join("Frameworks");
    if let Ok(entries) = std::fs::read_dir(fw_dir) {
        for entry in entries.flatten() {
            let p = entry.path().join("Info.plist");
            if let Ok(raw) = std::fs::read(p) {
                if let Ok(plist::Value::Dictionary(dict)) = plist::from_bytes(&raw) {
                    if dict
                        .get("SFSignForgeEmbedded")
                        .and_then(|v| v.as_boolean())
                        == Some(true)
                    {
                        return true;
                    }
                    if dict
                        .get("CFBundleIdentifier")
                        .and_then(|v| v.as_string())
                        .map(|s| s.starts_with("com.SideStore.SideStore"))
                        .unwrap_or(false)
                    {
                        return true;
                    }
                }
            }
        }
    }
    false
}

/// Prepare PlugIns/ and Watch/ before `Application::new`:
/// - For SignForge All-in-One / LiveContainer: KEEP `PlugIns/LiveProcess.appex` (enables
///   simultaneous Multi-App Multitask!) and strip other unused `.appex` plugins + `Watch/`.
/// - For normal apps: strip all `PlugIns/` and `Watch/` so free 10-App-ID accounts never waste
///   slots or fail installing mismatched extensions.
fn prepare_plugins_for_signing(app_dir: &Path) -> (bool, Vec<String>) {
    let is_container = is_container_app_bundle(app_dir);
    let mut notes = Vec::new();

    let watch_dir = app_dir.join("Watch");
    if watch_dir.exists() {
        let _ = std::fs::remove_dir_all(&watch_dir);
        notes.push("Stripped Watch/ companion bundle".to_string());
    }

    let plugins_dir = app_dir.join("PlugIns");
    if !plugins_dir.is_dir() {
        return (is_container, notes);
    }

    if !is_container {
        let _ = std::fs::remove_dir_all(&plugins_dir);
        notes.push("Stripped PlugIns/ extensions (preserves free Apple ID App ID quota)".to_string());
        return (false, notes);
    }

    // Container app: preserve LiveProcess.appex for Multitask, strip every other extension
    let mut kept_liveprocess = false;
    let mut stripped_others = 0usize;
    if let Ok(entries) = std::fs::read_dir(&plugins_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            let name = entry.file_name().to_string_lossy().to_string();
            if name.eq_ignore_ascii_case("LiveProcess.appex") {
                kept_liveprocess = true;
            } else {
                if path.is_dir() {
                    let _ = std::fs::remove_dir_all(&path);
                } else {
                    let _ = std::fs::remove_file(&path);
                }
                stripped_others += 1;
            }
        }
    }
    if kept_liveprocess {
        notes.push("Preserved PlugIns/LiveProcess.appex for Multi-App Multitask mode".to_string());
    }
    if stripped_others > 0 {
        notes.push(format!("Stripped {stripped_others} unused extension(s) from PlugIns/"));
    }
    (true, notes)
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum InstalledAppState {
    QueryFailed,
    NotInstalled,
    Installed(Vec<String>),
}

/// Prefer paid/organization active Apple Developer teams over free individual teams.
fn select_best_team(teams: Vec<DeveloperTeam>) -> Option<DeveloperTeam> {
    if teams.len() <= 1 {
        return teams.into_iter().next();
    }
    let score = |t: &DeveloperTeam| -> u8 {
        let active = t
            .status
            .as_deref()
            .map(|s| s.eq_ignore_ascii_case("active"))
            .unwrap_or(true);
        let is_org_or_enterprise = t
            .r#type
            .as_deref()
            .map(|ty| {
                let low = ty.to_ascii_lowercase();
                low.contains("company") || low.contains("organization") || low.contains("in-house")
            })
            .unwrap_or(false);
        let is_free = t
            .r#type
            .as_deref()
            .map(|ty| ty.to_ascii_lowercase().contains("free"))
            .unwrap_or(false);

        (if active { 4 } else { 0 })
            + (if is_org_or_enterprise { 2 } else { 0 })
            + (if !is_free { 1 } else { 0 })
    };

    teams.into_iter().max_by_key(score)
}

/// Smart certificate revocation priority when hitting Apple's 7460 certificate limit:
///   1. Revoke stale certs matching our own mobile machine_name or unknown machines FIRST
///   2. Explicitly PROTECT "SignForge PC" certs so PC <-> Mobile never fight in a revoke loop!
///   3. Only revoke "SignForge PC" as absolute last resort when no other cert exists.
fn choose_cert_serial_to_revoke(
    certs: &[DevelopmentCertificate],
    mobile_machine_name: &str,
) -> Option<String> {
    let mut ranked: Vec<(u8, String)> = certs
        .iter()
        .filter_map(|c| {
            let serial = c.serial_number.as_ref()?.clone();
            let mname = c.machine_name.as_deref().unwrap_or("").trim();
            let low = mname.to_ascii_lowercase();
            // Lower priority number = revoke FIRST
            let priority = if low == mobile_machine_name.to_ascii_lowercase() {
                0 // Stale cert from this same mobile device
            } else if low.contains("signforge pc") {
                3 // PROTECT SignForge PC cert to avoid PC <-> Mobile ping-pong!
            } else if low.contains("signforge") {
                1 // Older SignForge Mobile cert
            } else {
                2 // Other machine cert
            };
            Some((priority, serial))
        })
        .collect();

    ranked.sort_by_key(|(prio, _)| *prio);
    ranked.into_iter().next().map(|(_, serial)| serial)
}

pub async fn run_sideload_job(
    store: Arc<JobStore>,
    job_id: String,
    data_dir: PathBuf,
    req: SideloadRequest,
) {
    match run_sideload_inner(store.clone(), &job_id, &data_dir, req).await {
        Ok(msg) => store.complete(&job_id, msg),
        Err(err) => store.fail(&job_id, err),
    }
}

async fn run_sideload_inner(
    store: Arc<JobStore>,
    job_id: &str,
    data_dir: &Path,
    req: SideloadRequest,
) -> Result<String, String> {
    let check_cancelled = || -> Result<(), String> {
        if store.is_cancelled(job_id) {
            Err("Job cancelled by user".to_string())
        } else {
            Ok(())
        }
    };

    let ipa_path = PathBuf::from(&req.ipa_path);
    if !ipa_path.is_file() {
        return Err(format!("IPA file not found at '{}'", ipa_path.display()));
    }

    let pairing_path = PathBuf::from(&req.pairing_path);
    if !pairing_path.is_file() {
        return Err(format!(
            "Pairing file not found at '{}'. Pair once with SignForge PC or import .mobiledevicepairing.",
            pairing_path.display()
        ));
    }

    let apple_id = validate_apple_id(&req.apple_id)?;
    if req.apple_password.is_empty() {
        return Err("Apple ID password is required for on-device Zero-PC signing".to_string());
    }

    let device_ip = if req.device_ip.trim().is_empty() {
        DEFAULT_LOOPBACK_VPN_IP.to_string()
    } else {
        req.device_ip.trim().to_string()
    };

    let anisette_url = if req.anisette_url.trim().is_empty() {
        DEFAULT_ANISETTE_URL.to_string()
    } else {
        req.anisette_url.trim().trim_end_matches('/').to_string()
    };

    let anisette_serial = if req.anisette_serial.trim().is_empty() {
        "signforge-mobile".to_string()
    } else {
        req.anisette_serial.trim().to_string()
    };

    let machine_name = if req.machine_name.trim().is_empty() {
        "SignForge Mobile".to_string()
    } else {
        req.machine_name.trim().to_string()
    };

    // Serialize overlapping sideload jobs cleanly so Apple Portal / LocalDevVPN / Heartbeat never race
    let _job_lock = sideload_mutex().lock().await;
    check_cancelled()?;

    store.update(
        job_id,
        Some("init"),
        Some(8),
        Some(format!("Verifying LocalDevVPN connection at {device_ip}...")),
    );
    let vpn_check = check_local_vpn(&pairing_path, &device_ip).await;
    if !vpn_check.ok {
        return Err(vpn_check
            .error
            .unwrap_or_else(|| format!("LocalDevVPN unreachable at {device_ip}:62078")));
    }
    check_cancelled()?;

    let provider = build_tcp_provider(&pairing_path, &device_ip)?;
    let pairing_bytes = std::fs::read(&pairing_path)
        .map_err(|e| format!("Failed to read pairing file bytes: {e}"))?;

    let anisette_dir = data_dir.join("anisette_v3");
    let cert_store_dir = data_dir.join("sideload_store");
    std::fs::create_dir_all(&anisette_dir)
        .map_err(|e| format!("Failed to create anisette storage dir: {e}"))?;
    std::fs::create_dir_all(&cert_store_dir)
        .map_err(|e| format!("Failed to create sideload storage dir: {e}"))?;

    let redacted_id = redact_apple_id(&apple_id);
    store.update(
        job_id,
        Some("auth"),
        Some(16),
        Some(format!("Authenticating {redacted_id} via Private Anisette v3 ({anisette_url})")),
    );

    let spd_cache_path = apple_spd_cache_path(data_dir, &apple_id);
    let mut dev_session_opt: Option<DeveloperSession> = None;

    // 1. Try restoring cached Apple GrandSlam SPD session first (avoids repeat 2FA prompts
    //    across back-to-back renewals like AyuGram -> SignForge or weekly auto-renewals).
    if let Some(cached_spd) = load_cached_spd(&spd_cache_path) {
        if let Ok(cached_anisette) = RemoteV3AnisetteProvider::new(
            &anisette_url,
            Box::new(FsStorage::new(anisette_dir.clone())),
            anisette_serial.clone(),
        ) {
            if let Ok(mut cached_account) = AppleAccount::builder(&apple_id)
                .anisette_provider(cached_anisette)
                .build()
                .await
            {
                cached_account.spd = Some(cached_spd);
                match tokio::time::timeout(
                    Duration::from_secs(20),
                    DeveloperSession::from_account(&mut cached_account),
                )
                .await
                {
                    Ok(Ok(sess)) => {
                        store.update(
                            job_id,
                            Some("provision"),
                            Some(34),
                            Some("Restored saved Apple Developer session (no 2FA needed)".to_string()),
                        );
                        dev_session_opt = Some(sess);
                    }
                    _ => {
                        // Purge stale/expired SPD token so it isn't retried on every future job
                        let _ = std::fs::remove_file(&spd_cache_path);
                    }
                }
            }
        }
    }

    check_cancelled()?;

    // 2. Fall back to full Apple GrandSlam SRP + interactive 2FA login and cache fresh SPD.
    let mut dev_session = match dev_session_opt {
        Some(sess) => sess,
        None => {
            let anisette_provider = RemoteV3AnisetteProvider::new(
                &anisette_url,
                Box::new(FsStorage::new(anisette_dir)),
                anisette_serial,
            )
            .map_err(|e| format!("Failed to initialize RemoteV3 Anisette provider: {e}"))?;

            let store_2fa = store.clone();
            let job_id_2fa = job_id.to_string();
            let cancel_handles = store.cancel_handles(job_id);
            let tfa_callback = move |params: TwoFactorCallbackParams| {
                let store_inner = store_2fa.clone();
                let jid = job_id_2fa.clone();
                let cancel_handles_inner = cancel_handles.clone();
                async move {
                    let (tx, rx) = oneshot::channel::<Option<TwoFactorCallbackResponse>>();
                    store_inner.set_awaiting_2fa(&jid, TwoFactorChallengeDto::from(params), tx);

                    let timeout = tokio::time::sleep(Duration::from_secs(TWO_FACTOR_TIMEOUT_SECS));
                    tokio::pin!(timeout);

                    if let Some((flag, notify)) = cancel_handles_inner {
                        if flag.load(Ordering::SeqCst) {
                            return Err(rootcause::report!("Job cancelled by user").into());
                        }
                        tokio::select! {
                            res = rx => match res {
                                Ok(Some(resp)) => Ok(resp),
                                Ok(None) => Err(rootcause::report!("User cancelled Two-Factor Authentication").into()),
                                Err(_) => Err(rootcause::report!("2FA verification channel closed").into()),
                            },
                            _ = notify.notified() => {
                                Err(rootcause::report!("Job cancelled by user during 2FA").into())
                            },
                            _ = &mut timeout => {
                                Err(rootcause::report!("Two-Factor Authentication timed out after 5 minutes").into())
                            }
                        }
                    } else {
                        tokio::select! {
                            res = rx => match res {
                                Ok(Some(resp)) => Ok(resp),
                                Ok(None) => Err(rootcause::report!("User cancelled Two-Factor Authentication").into()),
                                Err(_) => Err(rootcause::report!("2FA verification channel closed").into()),
                            },
                            _ = &mut timeout => {
                                Err(rootcause::report!("Two-Factor Authentication timed out after 5 minutes").into())
                            }
                        }
                    }
                }
            };

            let mut account = AppleAccount::builder(&apple_id)
                .anisette_provider(anisette_provider)
                .login(&req.apple_password, tfa_callback)
                .await
                .map_err(|e| format!("Apple ID authentication failed: {e}"))?;

            check_cancelled()?;

            if let Some(ref fresh_spd) = account.spd {
                save_cached_spd(&spd_cache_path, fresh_spd);
            }

            store.update(
                job_id,
                Some("provision"),
                Some(34),
                Some("Authenticated with Apple GrandSlam — opening Developer Portal session".to_string()),
            );

            DeveloperSession::from_account(&mut account)
                .await
                .map_err(|e| format!("Failed to start Apple Developer session: {e}"))?
        }
    };

    check_cancelled()?;

    store.update(
        job_id,
        Some("sign"),
        Some(40),
        Some(format!(
            "Starting iOS Heartbeat & preparing {} via local VPN ({device_ip})...",
            ipa_path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "app.ipa".to_string())
        )),
    );

    // Keep a self-healing Heartbeat keep-alive open for the entire signing + AFC upload + install flow
    // so iOS 17–27 does not tear down Lockdown child services mid-transfer.
    let mut heartbeat_guard = Some(start_heartbeat_guard(&provider).await?);

    let device_info = tokio::time::timeout(
        Duration::from_secs(20),
        IdeviceInfo::from_device(&provider),
    )
    .await
    .map_err(|_| "Timed out reading device info over LocalDevVPN".to_string())?
    .map_err(|e| format!("Failed to read device info over LocalDevVPN: {e:?}"))?;

    let teams = dev_session
        .list_teams()
        .await
        .map_err(|e| format!("Failed to list Apple Developer teams: {e}"))?;
    let team = select_best_team(teams)
        .ok_or_else(|| "No Apple Developer teams available on this account".to_string())?;

    dev_session
        .ensure_device_registered(&team, &device_info.name, &device_info.udid, None)
        .await
        .map_err(|e| format!("Failed to register iPhone with Apple Developer Portal: {e}"))?;

    check_cancelled()?;

    // Smart certificate revocation protecting SignForge PC certificates from revocation ping-pong
    let storage = FsStorage::new(cert_store_dir);
    let mname_for_cb = machine_name.clone();
    let store_cert_cb = store.clone();
    let jid_cert_cb = job_id.to_string();
    let smart_revoke_cb: MaxCertsCallbackBox = Box::new(move |certs: Vec<DevelopmentCertificate>| {
        let mn = mname_for_cb.clone();
        let st = store_cert_cb.clone();
        let jid = jid_cert_cb.clone();
        Box::pin(async move {
            let picked = choose_cert_serial_to_revoke(&certs, &mn);
            if let Some(ref serial) = picked {
                st.update(
                    &jid,
                    Some("provision"),
                    None,
                    Some(format!(
                        "Apple certificate limit reached — revoking oldest non-PC cert ({serial})"
                    )),
                );
                Ok(Some(vec![serial.clone()]))
            } else {
                Ok(None)
            }
        })
    });
    let max_certs_behavior: MaxCertsBehavior<MaxCertsCallbackBox> =
        MaxCertsBehavior::Prompt(smart_revoke_cb);

    let cert_identity = CertificateIdentity::retrieve(
        &machine_name,
        &apple_id,
        &mut dev_session,
        &team,
        &storage,
        &max_certs_behavior,
    )
    .await
    .map_err(|e| format!("Failed to retrieve signing certificate: {e}"))?;
    let cert_der = cert_identity.certificate.to_der().unwrap_or_default();

    check_cancelled()?;

    store.update(
        job_id,
        Some("provision"),
        Some(46),
        Some("Signing certificate ready — unpacking IPA in isolated workspace...".to_string()),
    );

    // Extract IPA safely in a dedicated blocking thread so Tokio worker threads never stall HeartbeatGuard!
    let work_guard = TempDirGuard::create(data_dir, job_id)?;
    let extract_src = ipa_path.clone();
    let extract_dst = work_guard.path().to_path_buf();
    let (mut app, is_container_bundle, plugin_notes, original_bg_tasks) = tokio::task::spawn_blocking(move || -> Result<(Application, bool, Vec<String>, Vec<String>), String> {
        let app_dir = extract_ipa_safely(&extract_src, &extract_dst)?;
        let (is_container, notes) = prepare_plugins_for_signing(&app_dir);
        let app = Application::new(app_dir)
            .map_err(|e| format!("Failed to inspect extracted .app bundle: {e}"))?;
        let orig_bg: Vec<String> = app
            .bundle
            .app_info
            .get("BGTaskSchedulerPermittedIdentifiers")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|x| x.as_string().map(str::to_string))
                    .collect()
            })
            .unwrap_or_default();
        Ok((app, is_container, notes, orig_bg))
    })
    .await
    .map_err(|e| format!("IPA extraction worker aborted: {e}"))??;

    for note in plugin_notes {
        store.update(job_id, Some("provision"), None, Some(note));
    }

    let special = app.get_special_app();
    let main_bundle_id = app
        .main_bundle_id()
        .map_err(|e| format!("Failed to read CFBundleIdentifier from IPA: {e}"))?;
    let main_app_name = app
        .main_app_name()
        .map_err(|e| format!("Failed to read app name from IPA: {e}"))?;

    // Case-insensitive App ID lookup: Apple's Developer Portal enforces case-insensitive uniqueness
    // while SignForge PC registers lowercase `.teamid` suffixes (e.g. `com.app.abc123def4`).
    let team_suffix = format!(".{}", team.team_id);
    let base_bundle_id = if main_bundle_id
        .to_ascii_lowercase()
        .ends_with(&team_suffix.to_ascii_lowercase())
    {
        main_bundle_id[..main_bundle_id.len() - team_suffix.len()].to_string()
    } else {
        main_bundle_id.clone()
    };
    let expected_ci = format!("{}.{}", base_bundle_id, team.team_id);

    let existing_ids = dev_session
        .list_app_ids(&team, None)
        .await
        .map_err(|e| format!("Failed to list Apple App IDs: {e}"))?;

    let mut main_app_id = if let Some(found) = existing_ids
        .app_ids
        .iter()
        .find(|id| id.identifier.eq_ignore_ascii_case(&expected_ci))
    {
        store.update(
            job_id,
            Some("provision"),
            Some(50),
            Some(format!("Matched existing App ID '{}' for in-place renewal", found.identifier)),
        );
        found.clone()
    } else {
        let new_id = format!("{}.{}", base_bundle_id, team.team_id.to_lowercase());
        store.update(
            job_id,
            Some("provision"),
            Some(50),
            Some(format!("Registering new App ID '{new_id}'...")),
        );
        dev_session
            .add_app_id(&team, &main_app_name, &new_id, None)
            .await
            .map_err(|e| format!("Failed to register Apple App ID '{new_id}': {e}"))?
    };

    let main_app_id_str = main_app_id.identifier.clone();

    // Update main bundle + all kept extensions cleanly (specifically LiveProcess.appex -> <main>.LiveProcess)
    let main_bundle_dot = format!("{main_bundle_id}.");
    for ext in app.bundle.app_extensions_mut().iter_mut() {
        if let Some(ext_id) = ext.bundle_identifier().map(str::to_string) {
            let new_ext_id = if let Some(suffix) = ext_id.strip_prefix(&main_bundle_dot) {
                format!("{main_app_id_str}.{suffix}")
            } else if let Some(last_seg) = ext_id.rsplit('.').next() {
                format!("{main_app_id_str}.{last_seg}")
            } else {
                format!("{main_app_id_str}.ext")
            };
            ext.set_bundle_identifier(&new_ext_id);
        }
    }
    app.bundle.set_bundle_identifier(&main_app_id_str);

    // Preserve SignForge Mobile's exact BGTask identifier (`com.signforge.mobile.autorefresh`)
    // so Bundle::set_bundle_identifier's string replacement never breaks background auto-refresh!
    if original_bg_tasks
        .iter()
        .any(|id| id == "com.signforge.mobile.autorefresh")
    {
        let mut bg_list: Vec<plist::Value> = app
            .bundle
            .app_info
            .get("BGTaskSchedulerPermittedIdentifiers")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        if !bg_list
            .iter()
            .any(|v| v.as_string() == Some("com.signforge.mobile.autorefresh"))
        {
            bg_list.push(plist::Value::String(
                "com.signforge.mobile.autorefresh".to_string(),
            ));
        }
        app.bundle.app_info.insert(
            "BGTaskSchedulerPermittedIdentifiers".to_string(),
            plist::Value::Array(bg_list),
        );
    }

    // Tri-state query of installed entitlements so in-place renewal NEVER accidentally switches
    // an app like AyuGram off `/Library/AppGroupFallback`, AND transient VPN query failures NEVER
    // disable APG3427HIY on an app that already uses App Groups!
    let installed_state: InstalledAppState = {
        match tokio::time::timeout(Duration::from_secs(12), async {
            let mut ipx = InstallationProxyClient::connect(&provider).await?;
            ipx.get_apps(Some("User"), Some(vec![main_app_id_str.clone()])).await
        })
        .await
        {
            Ok(Ok(map)) => match map.get(&main_app_id_str).and_then(|v| v.as_dictionary()) {
                Some(dict) => {
                    let groups = dict
                        .get("Entitlements")
                        .and_then(|e| e.as_dictionary())
                        .and_then(|e| e.get("com.apple.security.application-groups"))
                        .and_then(|g| g.as_array())
                        .map(|arr| {
                            arr.iter()
                                .filter_map(|x| x.as_string().map(str::to_string))
                                .collect::<Vec<_>>()
                        })
                        .unwrap_or_default();
                    InstalledAppState::Installed(groups)
                }
                None => InstalledAppState::NotInstalled,
            },
            _ => InstalledAppState::QueryFailed,
        }
    };

    let was_installed = matches!(installed_state, InstalledAppState::Installed(_));
    let is_special_container = is_container_bundle
        || matches!(
            special,
            Some(
                SpecialApp::SideStoreLc
                    | SpecialApp::SideStore
                    | SpecialApp::AltStore
                    | SpecialApp::LiveContainer
            )
        );
    let is_livecontainer_family = is_container_bundle
        || matches!(
            special,
            Some(SpecialApp::SideStoreLc | SpecialApp::LiveContainer)
        );

    // Resolve all target App Groups to preserve/assign
    let target_groups: Option<Vec<String>> = match &installed_state {
        InstalledAppState::Installed(existing) => {
            if !existing.is_empty() {
                Some(existing.clone())
            } else if is_special_container {
                if Some(SpecialApp::SideStoreLc) == special {
                    Some(vec![format!("group.com.SideStore.SideStore.{}", team.team_id)])
                } else {
                    Some(vec![format!("group.{main_app_id_str}")])
                }
            } else {
                Some(Vec::new()) // Explicitly installed WITHOUT App Groups -> keep APG3427HIY off!
            }
        }
        InstalledAppState::NotInstalled => {
            if is_special_container {
                if Some(SpecialApp::SideStoreLc) == special {
                    Some(vec![format!("group.com.SideStore.SideStore.{}", team.team_id)])
                } else {
                    Some(vec![format!("group.{main_app_id_str}")])
                }
            } else {
                Some(Vec::new()) // New normal app matches SignForge PC (no forced App Group)
            }
        }
        InstalledAppState::QueryFailed => {
            if is_special_container {
                if Some(SpecialApp::SideStoreLc) == special {
                    Some(vec![format!("group.com.SideStore.SideStore.{}", team.team_id)])
                } else {
                    Some(vec![format!("group.{main_app_id_str}")])
                }
            } else {
                None // Do NOT mutate Portal APG3427HIY when device query failed transiently!
            }
        }
    };

    let mut active_group_identifier = format!("group.{main_app_id_str}");
    let mut assigned_app_groups: Vec<AppGroup> = Vec::new();

    if let Some(ref desired_groups) = target_groups {
        if !desired_groups.is_empty() {
            let existing_groups = dev_session
                .list_app_groups(&team, None)
                .await
                .map_err(|e| format!("Failed to list Apple App Groups: {e}"))?;

            main_app_id
                .ensure_group_feature(&mut dev_session, &team)
                .await
                .map_err(|e| format!("Failed to enable App Groups feature on App ID: {e}"))?;

            for desired_group in desired_groups {
                let app_group = if let Some(found) = existing_groups
                    .iter()
                    .find(|g| g.identifier.eq_ignore_ascii_case(desired_group))
                {
                    found.clone()
                } else {
                    dev_session
                        .add_app_group(&team, &main_app_name, desired_group, None)
                        .await
                        .map_err(|e| format!("Failed to register Apple App Group '{desired_group}': {e}"))?
                };

                dev_session
                    .assign_app_group(&team, &app_group, &main_app_id, None)
                    .await
                    .map_err(|e| format!("Failed to assign App Group '{}': {e}", app_group.identifier))?;

                if assigned_app_groups.is_empty() {
                    active_group_identifier = app_group.identifier.clone();
                }
                assigned_app_groups.push(app_group);
            }
        } else {
            // Confirmed installed without App Groups (or brand-new normal app): ensure APG3427HIY is off
            // so apps like AyuGram stay in their original `Library/AppGroupFallback` container!
            let portal_has_app_groups = main_app_id
                .features
                .get("APG3427HIY")
                .and_then(|v| v.as_boolean())
                .unwrap_or(false);
            if portal_has_app_groups {
                let mut disable_feats = plist::Dictionary::new();
                disable_feats.insert("APG3427HIY".to_string(), plist::Value::Boolean(false));
                if let Ok(updated_id) = dev_session
                    .update_app_id(&team, &main_app_id, disable_feats, None)
                    .await
                {
                    main_app_id = updated_id;
                }
            }
        }
    }

    if req.increased_memory_limit {
        let _ = dev_session
            .add_increased_memory_limit(&team, &main_app_id)
            .await;
    }

    app.apply_special_app_behavior(
        &special,
        &active_group_identifier,
        &cert_identity,
        Some(pairing_bytes.as_slice()),
        Some(&device_info.udid),
    )
    .await
    .map_err(|e| format!("Failed to prepare app container metadata: {e}"))?;

    check_cancelled()?;

    let main_provisioning_profile =
        download_verified_profile(&mut dev_session, &team, &main_app_id, &cert_der).await?;

    // Provision dedicated App ID + shared App Group + provisioning profile for every kept extension
    // (specifically `PlugIns/LiveProcess.appex` -> `<main_app_id>.LiveProcess` for Multitask mode!).
    let mut extension_profiles: Vec<(String, Profile, plist::Dictionary)> = Vec::new();
    let ext_descriptors: Vec<(String, String)> = app
        .bundle
        .app_extensions()
        .iter()
        .filter_map(|ext| {
            let bid = ext.bundle_identifier()?.to_string();
            let name = ext.bundle_name().unwrap_or("LiveProcess").to_string();
            Some((bid, name))
        })
        .collect();

    for (ext_bid, ext_name) in ext_descriptors {
        let mut ext_app_id = if let Some(found) = existing_ids
            .app_ids
            .iter()
            .find(|id| id.identifier.eq_ignore_ascii_case(&ext_bid))
        {
            found.clone()
        } else {
            store.update(
                job_id,
                Some("provision"),
                Some(54),
                Some(format!("Registering extension App ID '{ext_bid}' (Multitask LiveProcess)...")),
            );
            dev_session
                .add_app_id(&team, &ext_name, &ext_bid, None)
                .await
                .map_err(|e| format!("Failed to register extension App ID '{ext_bid}': {e}"))?
        };

        // Ensure extension bundle_id matches Apple Portal's exact casing
        let exact_ext_bid = ext_app_id.identifier.clone();
        if exact_ext_bid != ext_bid {
            for ext in app.bundle.app_extensions_mut().iter_mut() {
                if ext
                    .bundle_identifier()
                    .map(|b| b.eq_ignore_ascii_case(&exact_ext_bid))
                    .unwrap_or(false)
                {
                    ext.set_bundle_identifier(&exact_ext_bid);
                }
            }
        }

        if !assigned_app_groups.is_empty() {
            ext_app_id
                .ensure_group_feature(&mut dev_session, &team)
                .await
                .map_err(|e| format!("Failed to enable App Groups on extension '{exact_ext_bid}': {e}"))?;
            for grp in &assigned_app_groups {
                dev_session
                    .assign_app_group(&team, grp, &ext_app_id, None)
                    .await
                    .map_err(|e| {
                        format!(
                            "Failed to assign App Group '{}' to extension '{exact_ext_bid}': {e}",
                            grp.identifier
                        )
                    })?;
            }
        }

        let ext_profile =
            download_verified_profile(&mut dev_session, &team, &ext_app_id, &cert_der).await?;
        let parsed_ext = ProvisioningProfile::parse(ext_profile.encoded_profile.as_ref())
            .map_err(|e| format!("Failed to parse extension provisioning profile: {e}"))?;
        let is_liveprocess = exact_ext_bid.to_ascii_lowercase().ends_with("liveprocess");
        let ext_entitlements = expand_entitlements_for_bundle(
            parsed_ext.entitlements(),
            &team.team_id,
            &exact_ext_bid,
            is_livecontainer_family && is_liveprocess,
        );

        store.update(
            job_id,
            Some("provision"),
            Some(56),
            Some(format!("Provisioned dedicated profile for extension '{exact_ext_bid}'")),
        );
        extension_profiles.push((exact_ext_bid, ext_profile, ext_entitlements));
    }

    app.bundle
        .write_info()
        .map_err(|e| format!("Failed writing main Info.plist: {e}"))?;
    for ext in app.bundle.app_extensions_mut() {
        ext.write_info()
            .map_err(|e| format!("Failed writing extension Info.plist: {e}"))?;
    }
    for fw in app.bundle.frameworks_mut() {
        fw.write_info()
            .map_err(|e| format!("Failed writing framework Info.plist: {e}"))?;
    }

    check_cancelled()?;

    store.update(
        job_id,
        Some("sign"),
        Some(58),
        Some(format!("Signing {main_app_id_str} with Apple Development certificate...")),
    );

    // Run CPU-heavy code signing inside `spawn_blocking` so HeartbeatGuard's Marco/Polo loop
    // is never starved on large IPAs, using expanded entitlements matching SignForge PC 1:1!
    let bundle_dir_for_sign = app.bundle.bundle_dir.clone();
    let team_id_for_sign = team.team_id.clone();
    let main_bid_for_sign = main_app_id_str.clone();
    let main_profile_bytes = main_provisioning_profile.encoded_profile.as_ref().to_vec();
    let ext_sign_entries: Vec<(String, Vec<u8>, plist::Dictionary)> = extension_profiles
        .into_iter()
        .map(|(bid, prof, ent)| (bid, prof.encoded_profile.as_ref().to_vec(), ent))
        .collect();
    let private_key = cert_identity.private_key.clone();
    let signing_cert = cert_identity.certificate.clone();
    let parsed_main_for_chain = ProvisioningProfile::parse(&main_profile_bytes)
        .map_err(|e| format!("Failed parsing main provisioning profile: {e}"))?;
    let cert_chain = cert_identity
        .profile_to_certificate_chain(&parsed_main_for_chain)
        .map_err(|e| format!("Failed building Apple certificate chain: {e}"))?;
    let main_entitlements = expand_entitlements_for_bundle(
        parsed_main_for_chain.entitlements(),
        &team_id_for_sign,
        &main_bid_for_sign,
        is_livecontainer_family,
    );

    tokio::task::spawn_blocking(move || -> Result<(), String> {
        let signer = RustCryptoCmsSigner::new(private_key, signing_cert, cert_chain);
        let mut settings =
            BundleSigningSettings::new(&team_id_for_sign, main_entitlements, Some(&signer));
        settings.embedded_mobileprovision = Some(main_profile_bytes.as_slice());
        settings.embedded_mobileprovisions_by_bundle_id = ext_sign_entries
            .iter()
            .map(|(bid, bytes, _)| (bid.clone(), bytes.as_slice()))
            .collect::<BTreeMap<_, _>>();
        settings.entitlements_by_bundle_id = ext_sign_entries
            .iter()
            .map(|(bid, _, ent)| (bid.clone(), ent.clone()))
            .collect();

        sign_bundle(&bundle_dir_for_sign, &settings)
            .map_err(|e| format!("On-device code signing failed: {e}"))?;
        Ok(())
    })
    .await
    .map_err(|e| format!("Code signing worker aborted: {e}"))??;

    check_cancelled()?;

    store.update(
        job_id,
        Some("install"),
        Some(74),
        Some(format!("Uploading & installing {main_app_id_str} over LocalDevVPN ({device_ip})...")),
    );

    // Refresh Heartbeat cleanly right before AFC upload so long signing never leaves a stale socket
    drop(heartbeat_guard.take());
    heartbeat_guard = Some(start_heartbeat_guard(&provider).await?);

    let install_res = upload_and_install_resilient(
        &provider,
        &mut heartbeat_guard,
        &app.bundle.bundle_dir,
        &main_app_id_str,
        was_installed,
        &store,
        job_id,
    )
    .await;

    drop(heartbeat_guard);

    // Clean up extracted workspace on a blocking thread (work_guard Drop is our backup safety net)
    let cleanup_path = work_guard.path().to_path_buf();
    let _ = tokio::task::spawn_blocking(move || {
        let _ = std::fs::remove_dir_all(cleanup_path);
    })
    .await;

    install_res?;

    Ok(format!(
        "Successfully signed and installed {} ({main_app_id_str}) on-device (Zero-PC mode)",
        ipa_path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "IPA".to_string())
    ))
}

const STREAM_AFC_CHUNK_SIZE: usize = 512 * 1024; // 512 KiB streaming chunks (low RAM footprint on 4 GB iPhones)

fn compute_dir_size_sync(path: &Path) -> u64 {
    let mut total = 0u64;
    if let Ok(entries) = std::fs::read_dir(path) {
        for entry in entries.flatten() {
            let p = entry.path();
            if let Ok(meta) = std::fs::symlink_metadata(&p) {
                if meta.is_dir() {
                    total = total.saturating_add(compute_dir_size_sync(&p));
                } else if meta.is_file() {
                    total = total.saturating_add(meta.len());
                }
            }
        }
    }
    total
}

fn is_transient_tls_or_socket_error(err: &IdeviceError) -> bool {
    match err {
        IdeviceError::Socket(io_err) => {
            let msg = io_err.to_string().to_ascii_lowercase();
            matches!(
                io_err.kind(),
                std::io::ErrorKind::UnexpectedEof
                    | std::io::ErrorKind::ConnectionReset
                    | std::io::ErrorKind::BrokenPipe
                    | std::io::ErrorKind::TimedOut
            ) || msg.contains("close_notify")
                || msg.contains("unexpectedeof")
        }
        IdeviceError::Rustls(_) => true,
        other => {
            let s = other.to_string().to_ascii_lowercase();
            s.contains("close_notify") || s.contains("unexpectedeof") || s.contains("broken pipe")
        }
    }
}

async fn afc_mk_dir_idempotent(afc: &mut AfcClient, remote_dir: &str) -> Result<(), IdeviceError> {
    match afc.mk_dir(remote_dir).await {
        Ok(()) => Ok(()),
        Err(IdeviceError::Afc(AfcError::ObjectExists)) => Ok(()),
        Err(e) => Err(e),
    }
}

async fn afc_stream_upload_dir(
    afc: &mut AfcClient,
    local_root: &Path,
    remote_root: &str,
    uploaded: &mut u64,
    total_bytes: f64,
    store: &Arc<JobStore>,
    job_id: &str,
    last_pct: &Arc<AtomicU64>,
) -> Result<(), IdeviceError> {
    // Iterative BFS upload with a single shared 512 KiB buffer so deep framework trees
    // never stack-allocate multiple buffers or hold dozens of simultaneous ReadDir FDs.
    let mut queue: VecDeque<(PathBuf, String)> = VecDeque::new();
    queue.push_back((local_root.to_path_buf(), remote_root.to_string()));
    let mut buf = vec![0u8; STREAM_AFC_CHUNK_SIZE];

    while let Some((local_dir, remote_dir)) = queue.pop_front() {
        if store.is_cancelled(job_id) {
            return Err(IdeviceError::Socket(std::io::Error::new(
                std::io::ErrorKind::Interrupted,
                "Job cancelled by user",
            )));
        }
        afc_mk_dir_idempotent(afc, &remote_dir).await?;

        let mut children: Vec<(PathBuf, String)> = Vec::new();
        for entry_res in std::fs::read_dir(&local_dir).map_err(IdeviceError::Socket)? {
            let entry = entry_res.map_err(IdeviceError::Socket)?;
            let name = entry.file_name().to_string_lossy().to_string();
            children.push((entry.path(), format!("{remote_dir}/{name}")));
        }

        for (path, remote_child) in children {
            if store.is_cancelled(job_id) {
                return Err(IdeviceError::Socket(std::io::Error::new(
                    std::io::ErrorKind::Interrupted,
                    "Job cancelled by user",
                )));
            }
            let meta = std::fs::symlink_metadata(&path).map_err(IdeviceError::Socket)?;

            if meta.file_type().is_symlink() {
                let target = std::fs::read_link(&path)
                    .map_err(IdeviceError::Socket)?
                    .to_string_lossy()
                    .into_owned();
                afc.link(target, remote_child, LinkType::Symlink).await?;
            } else if meta.is_dir() {
                queue.push_back((path, remote_child));
            } else if meta.is_file() {
                let mut f = std::fs::File::open(&path).map_err(IdeviceError::Socket)?;
                let mut handle = afc.open(&remote_child, AfcFopenMode::WrOnly).await?;
                loop {
                    if store.is_cancelled(job_id) {
                        let _ = handle.close().await;
                        return Err(IdeviceError::Socket(std::io::Error::new(
                            std::io::ErrorKind::Interrupted,
                            "Job cancelled by user",
                        )));
                    }
                    let n = f.read(&mut buf).map_err(IdeviceError::Socket)?;
                    if n == 0 {
                        break;
                    }
                    handle.write_entire(&buf[..n]).await?;
                    *uploaded = uploaded.saturating_add(n as u64);
                    let pct = ((*uploaded as f64 / total_bytes) * 100.0).clamp(0.0, 100.0) as u64;
                    let mapped = (74 + (pct * 16 / 100)) as u8; // 74% -> 90%
                    let prev = last_pct.load(Ordering::Relaxed);
                    if pct >= prev + 20 || pct == 100 {
                        last_pct.store(pct, Ordering::Relaxed);
                        store.update(
                            job_id,
                            Some("install"),
                            Some(mapped),
                            Some(format!("AFC upload progress: {pct}%")),
                        );
                    } else {
                        store.update(job_id, Some("install"), Some(mapped), None);
                    }
                }
                handle.close().await?;
            }
        }
    }
    Ok(())
}

async fn cleanup_remote_stage_best_effort(provider: &TcpProvider, remote_stage: &str) {
    let _ = tokio::time::timeout(Duration::from_secs(12), async {
        if let Ok(mut afc_clean) = AfcClient::connect(provider).await {
            let _ = afc_clean.remove_all(remote_stage).await;
        }
    })
    .await;
}

/// Resilient 2-phase on-device installer that eliminates `UnexpectedEof` (`close_notify`) failures
/// at 90% on iOS 17–27 / LocalDevVPN by:
/// 1. Streaming AFC uploads in 512 KiB chunks (preventing 4 GB iPhone Jetsam pressure),
/// 2. Closing `AfcClient` completely BEFORE opening `InstallationProxyClient`,
/// 3. Refreshing `HeartbeatGuard` right before `install_with_callback`, and
/// 4. Auto-retrying `install_with_callback` directly against the already-uploaded `PublicStaging`
///    directory (or verifying fresh-install completion when `installd` dropped TLS after >=90%).
async fn upload_and_install_resilient(
    provider: &TcpProvider,
    heartbeat_guard: &mut Option<crate::device_ops::HeartbeatGuard>,
    bundle_dir: &Path,
    expected_bundle_id: &str,
    was_installed: bool,
    store: &Arc<JobStore>,
    job_id: &str,
) -> Result<(), String> {
    let dir_name = bundle_dir
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .ok_or_else(|| "Invalid signed app bundle directory name".to_string())?;
    let remote_stage = format!("PublicStaging/{dir_name}");
    let dir_for_size = bundle_dir.to_path_buf();
    let total_bytes = tokio::task::spawn_blocking(move || compute_dir_size_sync(&dir_for_size))
        .await
        .unwrap_or(1)
        .max(1) as f64;

    // Phase 1: Streaming AFC upload (with 1 automatic self-healing retry on transient socket drop)
    let mut upload_ok = false;
    let mut last_upload_err = String::new();
    for attempt in 1..=2u8 {
        if store.is_cancelled(job_id) {
            return Err("Job cancelled by user".to_string());
        }
        if attempt > 1 {
            store.update(
                job_id,
                Some("install"),
                Some(75),
                Some("LocalDevVPN reset during AFC upload — refreshing Heartbeat & retrying...".to_string()),
            );
            drop(heartbeat_guard.take());
            tokio::time::sleep(Duration::from_millis(900)).await;
            *heartbeat_guard = Some(start_heartbeat_guard(provider).await?);
        }

        let mut afc = match tokio::time::timeout(Duration::from_secs(20), AfcClient::connect(provider)).await {
            Ok(Ok(c)) => c,
            Ok(Err(e)) => {
                last_upload_err = format!("AFC connect failed: {}", format_idevice_error(&e));
                if attempt == 1 && is_transient_tls_or_socket_error(&e) {
                    continue;
                }
                return Err(format!("On-device upload failed: {last_upload_err}"));
            }
            Err(_) => {
                last_upload_err = "AFC connect timed out after 20s".to_string();
                if attempt == 1 {
                    continue;
                }
                return Err(format!("On-device upload failed: {last_upload_err}"));
            }
        };

        let _ = afc_mk_dir_idempotent(&mut afc, "PublicStaging").await;
        let _ = afc.remove_all(&remote_stage).await;

        let mut uploaded = 0u64;
        let last_pct = Arc::new(AtomicU64::new(0));
        match tokio::time::timeout(
            Duration::from_secs(600),
            afc_stream_upload_dir(
                &mut afc,
                bundle_dir,
                &remote_stage,
                &mut uploaded,
                total_bytes,
                store,
                job_id,
                &last_pct,
            ),
        )
        .await
        {
            Ok(Ok(())) => {
                // Explicitly drop AFC socket BEFORE connecting InstallationProxyClient!
                drop(afc);
                upload_ok = true;
                break;
            }
            Ok(Err(e)) => {
                drop(afc);
                if store.is_cancelled(job_id) {
                    cleanup_remote_stage_best_effort(provider, &remote_stage).await;
                    return Err("Job cancelled by user".to_string());
                }
                last_upload_err = format_idevice_error(&e);
                if attempt == 1 && is_transient_tls_or_socket_error(&e) {
                    continue;
                }
                cleanup_remote_stage_best_effort(provider, &remote_stage).await;
                return Err(format!("On-device upload failed: {last_upload_err}"));
            }
            Err(_) => {
                drop(afc);
                last_upload_err = "AFC upload timed out after 10 minutes".to_string();
                cleanup_remote_stage_best_effort(provider, &remote_stage).await;
                return Err(format!("On-device upload failed: {last_upload_err}"));
            }
        }
    }
    if !upload_ok {
        cleanup_remote_stage_best_effort(provider, &remote_stage).await;
        return Err(format!("On-device upload failed: {last_upload_err}"));
    }

    // Phase 2: Fresh Heartbeat + InstallationProxyClient with automatic retry on UnexpectedEof
    // without needing to re-upload the already-staged bundle!
    let mut options = plist::Dictionary::new();
    options.insert(
        "PackageType".to_string(),
        plist::Value::String("Developer".to_string()),
    );

    let mut last_install_err: String;
    let mut result: Result<(), String> = Err("On-device install failed".to_string());

    for attempt in 1..=2u8 {
        if store.is_cancelled(job_id) {
            result = Err("Job cancelled by user".to_string());
            break;
        }
        if attempt == 1 {
            // Brief breather after closing AFC so lockdownd settles cleanly on LocalDevVPN
            drop(heartbeat_guard.take());
            tokio::time::sleep(Duration::from_millis(350)).await;
            match start_heartbeat_guard(provider).await {
                Ok(hb) => *heartbeat_guard = Some(hb),
                Err(e) => {
                    result = Err(e);
                    break;
                }
            }
            store.update(
                job_id,
                Some("install"),
                Some(90),
                Some("Installing signed app via iOS installation_proxy...".to_string()),
            );
        } else {
            store.update(
                job_id,
                Some("install"),
                Some(91),
                Some("iOS closed TLS socket during install — refreshing Heartbeat & retrying staged install...".to_string()),
            );
            drop(heartbeat_guard.take());
            tokio::time::sleep(Duration::from_millis(1200)).await;
            match start_heartbeat_guard(provider).await {
                Ok(hb) => *heartbeat_guard = Some(hb),
                Err(e) => {
                    result = Err(e);
                    break;
                }
            }
        }

        let mut instproxy = match tokio::time::timeout(
            Duration::from_secs(20),
            InstallationProxyClient::connect(provider),
        )
        .await
        {
            Ok(Ok(c)) => c,
            Ok(Err(e)) => {
                last_install_err = format_idevice_error(&e);
                if attempt == 1 && is_transient_tls_or_socket_error(&e) {
                    continue;
                }
                result = Err(format!("On-device install failed: {last_install_err}"));
                break;
            }
            Err(_) => {
                last_install_err = "installation_proxy connect timed out after 20s".to_string();
                if attempt == 1 {
                    continue;
                }
                result = Err(format!("On-device install failed: {last_install_err}"));
                break;
            }
        };

        let highest_pct = Arc::new(AtomicU64::new(0));
        let highest_for_cb = highest_pct.clone();
        let store_cb = store.clone();
        let jid_cb = job_id.to_string();

        let call_res = tokio::time::timeout(
            Duration::from_secs(300),
            instproxy.install_with_callback(
                remote_stage.clone(),
                Some(plist::Value::Dictionary(options.clone())),
                move |(pct, _state): (u64, ())| {
                    let st = store_cb.clone();
                    let jid = jid_cb.clone();
                    let hp = highest_for_cb.clone();
                    async move {
                        let clamped = pct.min(100);
                        let prev = hp.fetch_max(clamped, Ordering::Relaxed);
                        let mapped = (90 + (clamped * 8 / 100)) as u8;
                        let log_msg = if clamped >= prev + 25 || clamped == 100 {
                            Some(format!("iOS install progress: {clamped}%"))
                        } else {
                            None
                        };
                        st.update(&jid, Some("install"), Some(mapped), log_msg);
                    }
                },
                (),
            ),
        )
        .await;

        match call_res {
            Ok(Ok(())) => {
                result = Ok(());
                break;
            }
            Ok(Err(e)) => {
                let reached = highest_pct.load(Ordering::Relaxed);
                last_install_err = format_idevice_error(&e);
                if is_transient_tls_or_socket_error(&e) {
                    // On iOS 26/27, installd sometimes closes TLS without close_notify right at 90-100%.
                    // Only treat `apps.contains_key` as proof of success for FRESH installs (`!was_installed`);
                    // for in-place renewals where the app was already installed, fall through to retry #2
                    // so a failed renewal can never be falsely reported as succeeded!
                    if reached >= 90 && !was_installed {
                        if let Ok(Ok(apps)) = tokio::time::timeout(Duration::from_secs(12), async {
                            let mut check_proxy = InstallationProxyClient::connect(provider).await?;
                            check_proxy
                                .get_apps(Some("User"), Some(vec![expected_bundle_id.to_string()]))
                                .await
                        })
                        .await
                        {
                            if apps.contains_key(expected_bundle_id) {
                                store.update(
                                    job_id,
                                    Some("install"),
                                    Some(98),
                                    Some("Verified fresh app installation succeeded after iOS TLS EOF".to_string()),
                                );
                                result = Ok(());
                                break;
                            }
                        }
                    }
                    if attempt == 1 {
                        continue;
                    }
                }
                result = Err(format!("On-device install failed: {last_install_err}"));
                break;
            }
            Err(_) => {
                last_install_err = "iOS installation_proxy timed out after 5 minutes".to_string();
                result = Err(format!("On-device install failed: {last_install_err}"));
                break;
            }
        }
    }

    // Always clean up PublicStaging/<dir> on every exit path (success, verified EOF, or error)
    cleanup_remote_stage_best_effort(provider, &remote_stage).await;

    result
}
