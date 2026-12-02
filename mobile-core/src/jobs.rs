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
    dev::developer_session::DeveloperSession,
    sideload::{
        SideloaderBuilder, TeamSelection,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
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
    let dev_session = match dev_session_opt {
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

    let mut sideloader = SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
        dev_session,
        apple_id.clone(),
    )
    .team_selection(TeamSelection::First)
    .max_certs_behavior(MaxCertsBehavior::Revoke)
    .extensions_behavior(ExtensionsBehaviorSelection::Fixed(
        ExtensionsBehavior::ReuseMain,
    ))
    .storage(Box::new(FsStorage::new(cert_store_dir)))
    .machine_name(machine_name)
    .delete_app_after_install(true)
    .build();

    store.update(
        job_id,
        Some("sign"),
        Some(44),
        Some(format!(
            "Starting iOS Heartbeat & signing {} via local VPN ({device_ip})...",
            ipa_path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_else(|| "app.ipa".to_string())
        )),
    );

    // Keep an active Heartbeat keep-alive open for the entire signing + AFC upload + install flow
    // so iOS 17–27 does not tear down Lockdown child services mid-transfer.
    let _heartbeat = start_heartbeat_guard(&provider).await?;

    let store_prog = store.clone();
    let job_id_prog = job_id.to_string();
    let progress_cb = move |fraction: f32| {
        let s = store_prog.clone();
        let jid = job_id_prog.clone();
        async move {
            let pct = (45.0 + fraction.clamp(0.0, 1.0) * 50.0) as u8;
            let stage = if fraction < 0.6 { "sign" } else { "install" };
            s.update(
                &jid,
                Some(stage),
                Some(pct),
                Some(format!("On-device signing progress: {}%", (fraction * 100.0) as u8)),
            );
        }
    };

    sideloader
        .install_app(
            &provider,
            ipa_path.clone(),
            req.increased_memory_limit,
            Some(progress_cb),
            Some(pairing_bytes.as_slice()),
        )
        .await
        .map_err(|e| format!("On-device sign & install failed: {e:?}"))?;

    Ok(format!(
        "Successfully signed and installed {} on-device (Zero-PC mode)",
        ipa_path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "IPA".to_string())
    ))
}
