// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

use crate::device_ops::{
    DEFAULT_LOOPBACK_VPN_IP, build_tcp_provider, check_local_vpn, start_heartbeat_guard,
};
use chrono::Utc;
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
    auth::apple_account::{
        AppleAccount, TrustedNumber, TwoFactorCallbackParams, TwoFactorCallbackResponse,
    },
    dev::{
        app_groups::AppGroupsApi,
        app_ids::{AppIdsApi, Profile},
        developer_session::DeveloperSession,
        devices::DevicesApi,
        teams::TeamsApi,
    },
    sideload::{
        application::{Application, SpecialApp},
        builder::MaxCertsBehavior,
        cert_identity::CertificateIdentity,
        install as sideload_install,
        sign as sideload_sign,
    },
    util::{
        callbacks::MaxCertsCallbackBox,
        device::IdeviceInfo,
        fs_storage::FsStorage,
    },
};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use tokio::sync::oneshot;
use uuid::Uuid;

pub const DEFAULT_ANISETTE_URL: &str = "https://ani.jkcoxson.com";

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
    pub stage: String,  // "init" | "auth" | "awaiting_2fa" | "provision" | "sign" | "install" | "done" | "error"
    pub progress: u8,
    pub logs: Vec<String>,
    pub error: Option<String>,
    pub two_factor: Option<TwoFactorChallengeDto>,
    pub updated_at: String,
}

struct JobEntry {
    snapshot: JobSnapshot,
    pending_2fa_tx: Option<oneshot::Sender<Option<TwoFactorCallbackResponse>>>,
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
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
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

    pub fn submit_2fa(&self, id: &str, req: TwoFactorSubmitRequest) -> Result<(), String> {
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

        tx.send(response)
            .map_err(|_| "2FA prompt channel already closed".to_string())
    }

    pub fn complete(&self, id: &str, msg: String) {
        if let Ok(mut map) = self.jobs.lock() {
            if let Some(entry) = map.get_mut(id) {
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
    for b in apple_id.trim().to_lowercase().as_bytes() {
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
    if plist::to_writer_binary(&mut buf, spd).is_ok() {
        let _ = std::fs::write(path, buf);
    }
}

/// Extracts the `Entitlements` dictionary from a CMS-signed `.mobileprovision` blob.
fn extract_profile_entitlements(raw_profile: &[u8]) -> plist::Dictionary {
    let start = raw_profile
        .windows(b"<?xml".len())
        .position(|w| w == b"<?xml")
        .or_else(|| raw_profile.windows(b"<plist".len()).position(|w| w == b"<plist"));
    let end = raw_profile
        .windows(b"</plist>".len())
        .rposition(|w| w == b"</plist>")
        .map(|i| i + b"</plist>".len());

    if let (Some(s), Some(e)) = (start, end) {
        if e > s {
            if let Ok(plist::Value::Dictionary(dict)) = plist::from_bytes(&raw_profile[s..e]) {
                if let Some(ent) = dict.get("Entitlements").and_then(|v| v.as_dictionary()) {
                    return ent.clone();
                }
            }
        }
    }
    plist::Dictionary::new()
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

    let apple_id = req.apple_id.trim().to_string();
    if apple_id.is_empty() || !apple_id.contains('@') {
        return Err("A valid Apple ID email is required for on-device Zero-PC signing".to_string());
    }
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
    let provider = build_tcp_provider(&pairing_path, &device_ip)?;
    let pairing_bytes = std::fs::read(&pairing_path)
        .map_err(|e| format!("Failed to read pairing file bytes: {e}"))?;

    let anisette_dir = data_dir.join("anisette_v3");
    let cert_store_dir = data_dir.join("sideload_store");
    std::fs::create_dir_all(&anisette_dir)
        .map_err(|e| format!("Failed to create anisette storage dir: {e}"))?;
    std::fs::create_dir_all(&cert_store_dir)
        .map_err(|e| format!("Failed to create sideload storage dir: {e}"))?;

    store.update(
        job_id,
        Some("auth"),
        Some(16),
        Some(format!("Authenticating {apple_id} via Private Anisette v3 ({anisette_url})")),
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
                if let Ok(sess) = DeveloperSession::from_account(&mut cached_account).await {
                    store.update(
                        job_id,
                        Some("provision"),
                        Some(34),
                        Some("Restored saved Apple Developer session (no 2FA needed)".to_string()),
                    );
                    dev_session_opt = Some(sess);
                }
            }
        }
    }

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
            let tfa_callback = move |params: TwoFactorCallbackParams| {
                let store_inner = store_2fa.clone();
                let jid = job_id_2fa.clone();
                async move {
                    let (tx, rx) = oneshot::channel::<Option<TwoFactorCallbackResponse>>();
                    store_inner.set_awaiting_2fa(&jid, TwoFactorChallengeDto::from(params), tx);
                    match rx.await {
                        Ok(Some(resp)) => Ok(resp),
                        Ok(None) => Err(rootcause::report!("User cancelled Two-Factor Authentication").into()),
                        Err(_) => Err(rootcause::report!("2FA verification channel closed").into()),
                    }
                }
            };

            let mut account = AppleAccount::builder(&apple_id)
                .anisette_provider(anisette_provider)
                .login(&req.apple_password, tfa_callback)
                .await
                .map_err(|e| format!("Apple ID authentication failed: {e}"))?;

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

    // Keep an active Heartbeat keep-alive open for the entire signing + AFC upload + install flow
    // so iOS 17–27 does not tear down Lockdown child services mid-transfer.
    let _heartbeat = start_heartbeat_guard(&provider).await?;

    let device_info = IdeviceInfo::from_device(&provider)
        .await
        .map_err(|e| format!("Failed to read device info over LocalDevVPN: {e:?}"))?;

    let teams = dev_session
        .list_teams()
        .await
        .map_err(|e| format!("Failed to list Apple Developer teams: {e}"))?;
    let team = teams
        .into_iter()
        .next()
        .ok_or_else(|| "No Apple Developer teams available on this account".to_string())?;

    dev_session
        .ensure_device_registered(&team, &device_info.name, &device_info.udid, None)
        .await
        .map_err(|e| format!("Failed to register iPhone with Apple Developer Portal: {e}"))?;

    let storage = FsStorage::new(cert_store_dir);
    let max_certs_behavior: MaxCertsBehavior<MaxCertsCallbackBox> = MaxCertsBehavior::Revoke;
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

    store.update(
        job_id,
        Some("provision"),
        Some(48),
        Some("Signing certificate ready — resolving App ID & provisioning profile...".to_string()),
    );

    let mut app = Application::new(ipa_path.clone())
        .map_err(|e| format!("Failed to extract IPA bundle: {e}"))?;
    let special = app.get_special_app();
    let main_bundle_id = app
        .main_bundle_id()
        .map_err(|e| format!("Failed to read CFBundleIdentifier from IPA: {e}"))?;
    let main_app_name = app
        .main_app_name()
        .map_err(|e| format!("Failed to read app name from IPA: {e}"))?;

    // Case-insensitive App ID lookup: Apple's Developer Portal enforces case-insensitive uniqueness
    // while SignForge PC registers lowercase `.teamid` suffixes (e.g. `com.app.q6jupzxd56`). Matching
    // case-insensitively reuses existing App IDs cleanly (preventing DeveloperError 9401) AND ensures
    // exact case-preserving in-place renewal on iOS without data loss or duplicate icons!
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
            Some(52),
            Some(format!("Matched existing App ID '{}' for in-place renewal", found.identifier)),
        );
        found.clone()
    } else {
        let new_id = format!("{}.{}", base_bundle_id, team.team_id.to_lowercase());
        store.update(
            job_id,
            Some("provision"),
            Some(52),
            Some(format!("Registering new App ID '{new_id}'...")),
        );
        dev_session
            .add_app_id(&team, &main_app_name, &new_id, None)
            .await
            .map_err(|e| format!("Failed to register Apple App ID '{new_id}': {e}"))?
    };

    let main_app_id_str = main_app_id.identifier.clone();

    // Update main bundle + all PlugIns extensions cleanly (even if an extension had a prior prefix)
    for ext in app.bundle.app_extensions_mut().iter_mut() {
        if let Some(ext_id) = ext.bundle_identifier().map(str::to_string) {
            let new_ext_id = if ext_id.starts_with(&main_bundle_id) && ext_id.len() > main_bundle_id.len() {
                format!("{}{}", main_app_id_str, &ext_id[main_bundle_id.len()..])
            } else if let Some(last_seg) = ext_id.rsplit('.').next() {
                format!("{main_app_id_str}.{last_seg}")
            } else {
                format!("{main_app_id_str}.ext")
            };
            ext.set_bundle_identifier(&new_ext_id);
        }
    }
    app.bundle.set_bundle_identifier(&main_app_id_str);

    // Inspect whether this exact Bundle ID is ALREADY installed on the iPhone so in-place renewal
    // preserves its exact `com.apple.security.application-groups` state!
    // CRITICAL: Apps like AyuGram/Swiftgram fall back to `Library/AppGroupFallback` when installed
    // without an App Group; suddenly adding an App Group on renewal switches them to a brand-new
    // empty shared container and makes all chats/login appear wiped!
    let installed_app_groups: Option<Vec<String>> = {
        use idevice::{IdeviceService, installation_proxy::InstallationProxyClient};
        match InstallationProxyClient::connect(&provider).await {
            Ok(mut ipx) => match ipx.get_apps(Some("User"), Some(vec![main_app_id_str.clone()])).await {
                Ok(map) => map
                    .get(&main_app_id_str)
                    .and_then(|v| v.as_dictionary())
                    .map(|dict| {
                        dict.get("Entitlements")
                            .and_then(|e| e.as_dictionary())
                            .and_then(|e| e.get("com.apple.security.application-groups"))
                            .and_then(|g| g.as_array())
                            .map(|arr| {
                                arr.iter()
                                    .filter_map(|x| x.as_string().map(str::to_string))
                                    .collect::<Vec<_>>()
                            })
                            .unwrap_or_default()
                    }),
                Err(_) => None,
            },
            Err(_) => None,
        }
    };

    let is_special_container = matches!(
        special,
        Some(
            SpecialApp::SideStoreLc
                | SpecialApp::SideStore
                | SpecialApp::AltStore
                | SpecialApp::LiveContainer
        )
    );

    // Determine whether this app should have an App Group attached:
    //  1. Special container apps (SignForge All-in-One / LiveContainer / SideStore) ALWAYS need one.
    //  2. Already-installed normal apps KEEP an App Group ONLY if they already had one installed.
    //  3. Brand-new normal apps match SignForge PC (no forced App Group), ensuring 1:1 PC <-> Mobile parity.
    let target_group_id: Option<String> = if is_special_container {
        if let Some(existing_group) = installed_app_groups.as_ref().and_then(|v| v.first()) {
            Some(existing_group.clone())
        } else if Some(SpecialApp::SideStoreLc) == special {
            Some(format!("group.com.SideStore.SideStore.{}", team.team_id))
        } else {
            Some(format!("group.{main_app_id_str}"))
        }
    } else if let Some(existing_group) = installed_app_groups.as_ref().and_then(|v| v.first()) {
        Some(existing_group.clone())
    } else {
        None
    };

    let mut active_group_identifier = format!("group.{main_app_id_str}");

    if let Some(desired_group) = target_group_id {
        let existing_groups = dev_session
            .list_app_groups(&team, None)
            .await
            .map_err(|e| format!("Failed to list Apple App Groups: {e}"))?;

        let app_group = if let Some(found) = existing_groups
            .iter()
            .find(|g| g.identifier.eq_ignore_ascii_case(&desired_group))
        {
            found.clone()
        } else {
            dev_session
                .add_app_group(&team, &main_app_name, &desired_group, None)
                .await
                .map_err(|e| format!("Failed to register Apple App Group '{desired_group}': {e}"))?
        };

        main_app_id
            .ensure_group_feature(&mut dev_session, &team)
            .await
            .map_err(|e| format!("Failed to enable App Groups feature on App ID: {e}"))?;

        dev_session
            .assign_app_group(&team, &app_group, &main_app_id, None)
            .await
            .map_err(|e| format!("Failed to assign App Group '{}': {e}", app_group.identifier))?;

        active_group_identifier = app_group.identifier;
    } else {
        // Ensure App Groups stays disabled on Apple Portal if it was previously toggled on accidentally,
        // so the app stays in its original private container (`Documents/` / `Library/AppGroupFallback`).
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

    let main_provisioning_profile = dev_session
        .download_team_provisioning_profile(&team, &main_app_id, None)
        .await
        .map_err(|e| format!("Failed to download provisioning profile: {e}"))?;

    let main_entitlements = extract_profile_entitlements(main_provisioning_profile.encoded_profile.as_ref());
    let mut provisioning_profiles: Vec<(String, Profile, plist::Dictionary)> = app
        .bundle
        .app_extensions()
        .iter()
        .map(|ext| {
            (
                ext.bundle_identifier().unwrap_or_default().to_string(),
                main_provisioning_profile.clone(),
                main_entitlements.clone(),
            )
        })
        .collect();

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

    store.update(
        job_id,
        Some("sign"),
        Some(58),
        Some(format!("Signing {main_app_id_str} with Apple Development certificate...")),
    );

    let store_prog = store.clone();
    let job_id_prog = job_id.to_string();
    let sign_cb = move |fraction: f32| {
        let s = store_prog.clone();
        let jid = job_id_prog.clone();
        async move {
            let pct = (58.0 + fraction.clamp(0.0, 1.0) * 14.0) as u8;
            s.update(&jid, Some("sign"), Some(pct), None);
        }
    };

    sideload_sign::sign(
        &mut app,
        &cert_identity,
        &main_provisioning_profile,
        &mut provisioning_profiles,
        &special,
        &team,
        Some(sign_cb),
    )
    .await
    .map_err(|e| format!("On-device code signing failed: {e}"))?;

    store.update(
        job_id,
        Some("install"),
        Some(74),
        Some(format!("Uploading & installing {main_app_id_str} over LocalDevVPN ({device_ip})...")),
    );

    let store_inst = store.clone();
    let job_id_inst = job_id.to_string();
    let last_pct = Arc::new(Mutex::new(0u64));
    let install_res = sideload_install::install_app(&provider, &app.bundle.bundle_dir, move |pct| {
        let mapped = (74 + (pct.min(100) * 24 / 100)) as u8;
        let should_log = if let Ok(mut guard) = last_pct.lock() {
            if pct >= *guard + 20 || pct == 100 {
                *guard = pct;
                true
            } else {
                false
            }
        } else {
            false
        };
        let log_line = if should_log {
            Some(format!("iOS install progress: {pct}%"))
        } else {
            None
        };
        store_inst.update(&job_id_inst, Some("install"), Some(mapped), log_line);
    })
    .await;

    let _ = std::fs::remove_dir_all(&app.bundle.bundle_dir);

    install_res.map_err(|e| format!("On-device install failed: {e:?}"))?;

    Ok(format!(
        "Successfully signed and installed {} ({main_app_id_str}) on-device (Zero-PC mode)",
        ipa_path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "IPA".to_string())
    ))
}
