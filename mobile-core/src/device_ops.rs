// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

use crate::profile_parser::{ParsedProfile, parse_mobileprovision_bytes, profile_matches_bundle_id};
use idevice::{
    IdeviceError, IdeviceService,
    heartbeat::HeartbeatClient,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    misagent::MisagentClient,
    pairing_file::PairingFile,
    provider::TcpProvider,
};
use serde::{Deserialize, Serialize};
use std::io::ErrorKind;
use std::net::IpAddr;
use std::path::Path;
use std::time::Duration;

pub const DEFAULT_LOOPBACK_VPN_IP: &str = "10.7.0.1";

/// Unwraps `IdeviceError::Socket(io::Error)` so the real OS / TLS error cause is never hidden.
pub fn format_idevice_error(err: &IdeviceError) -> String {
    match err {
        IdeviceError::Socket(io_err) => format!("{io_err} ({:?})", io_err.kind()),
        IdeviceError::Rustls(tls_err) => format!("TLS error: {tls_err}"),
        other => format!("{other}"),
    }
}

fn is_subnet_reset_error(err: &IdeviceError) -> bool {
    match err {
        IdeviceError::Socket(io_err) => matches!(
            io_err.kind(),
            ErrorKind::ConnectionReset | ErrorKind::BrokenPipe | ErrorKind::UnexpectedEof
        ),
        _ => false,
    }
}

/// Self-healing RAII guard that keeps an iOS `com.apple.mobile.heartbeat` Marco/Polo session alive
/// over TCP. If iOS or `LocalDevVPN` resets the Heartbeat socket mid-signing or during a large
/// AFC upload, this guard automatically reconnects so `installation_proxy` does not fail with
/// `UnexpectedEof` (`peer closed connection without sending TLS close_notify`) at 90%.
pub struct HeartbeatGuard {
    handle: tokio::task::JoinHandle<()>,
}

impl Drop for HeartbeatGuard {
    fn drop(&mut self) {
        self.handle.abort();
    }
}

pub async fn start_heartbeat_guard(provider: &TcpProvider) -> Result<HeartbeatGuard, String> {
    let initial_hb = tokio::time::timeout(
        Duration::from_secs(8),
        HeartbeatClient::connect(provider),
    )
    .await
    .map_err(|_| "Timed out starting iOS Heartbeat keep-alive (8s)".to_string())?
    .map_err(|e| format!("Failed to start iOS Heartbeat keep-alive: {}", format_idevice_error(&e)))?;

    let provider_clone = TcpProvider {
        addr: provider.addr,
        scope_id: provider.scope_id,
        pairing_file: provider.pairing_file.clone(),
        label: provider.label.clone(),
    };
    let (ready_tx, ready_rx) = tokio::sync::oneshot::channel::<Result<(), String>>();
    let handle = tokio::spawn(async move {
        let mut ready_tx = Some(ready_tx);
        let mut hb_opt = Some(initial_hb);
        let mut interval: u64 = 15;
        let mut consecutive_reconnect_failures: u32 = 0;

        loop {
            let hb = match hb_opt.as_mut() {
                Some(client) => client,
                None => {
                    match tokio::time::timeout(
                        Duration::from_secs(8),
                        HeartbeatClient::connect(&provider_clone),
                    )
                    .await
                    {
                        Ok(Ok(new_client)) => {
                            hb_opt = Some(new_client);
                            hb_opt.as_mut().unwrap()
                        }
                        Ok(Err(_)) | Err(_) => {
                            consecutive_reconnect_failures += 1;
                            if consecutive_reconnect_failures >= 15 {
                                break;
                            }
                            tokio::time::sleep(Duration::from_millis(650)).await;
                            continue;
                        }
                    }
                }
            };

            match hb.get_marco(interval + 5).await {
                Ok(next_interval) => {
                    interval = next_interval.clamp(5, 60);
                    if let Err(e) = hb.send_polo().await {
                        if let Some(tx) = ready_tx.take() {
                            if tx
                                .send(Err(format!(
                                    "Heartbeat polo failed: {}",
                                    format_idevice_error(&e)
                                )))
                                .is_ok()
                            {
                                break;
                            }
                        }
                        // Drop dead socket and transparently reconnect on next iteration
                        consecutive_reconnect_failures += 1;
                        if consecutive_reconnect_failures >= 15 {
                            break;
                        }
                        hb_opt = None;
                        tokio::time::sleep(Duration::from_millis(500)).await;
                        continue;
                    }
                    consecutive_reconnect_failures = 0;
                    if let Some(tx) = ready_tx.take() {
                        let _ = tx.send(Ok(()));
                    }
                }
                Err(e) => {
                    if let Some(tx) = ready_tx.take() {
                        if tx
                            .send(Err(format!(
                                "Heartbeat marco failed: {}",
                                format_idevice_error(&e)
                            )))
                            .is_ok()
                        {
                            break;
                        }
                    }
                    // Self-heal: iOS dropped idle heartbeat during heavy signing/upload — reconnect!
                    consecutive_reconnect_failures += 1;
                    if consecutive_reconnect_failures >= 15 {
                        break;
                    }
                    hb_opt = None;
                    tokio::time::sleep(Duration::from_millis(500)).await;
                }
            }
        }
    });

    // Wrap immediately in HeartbeatGuard so cancelling this future while awaiting `ready_rx`
    // still aborts the spawned Heartbeat task via `Drop`.
    let guard = HeartbeatGuard { handle };

    // Give iOS up to 450ms to exchange the initial Marco/Polo ping before spawning child services;
    // fail fast if the Heartbeat session immediately terminated.
    match tokio::time::timeout(Duration::from_millis(450), ready_rx).await {
        Ok(Ok(Err(err))) => {
            return Err(err);
        }
        Ok(Err(_)) => {
            return Err("iOS Heartbeat keep-alive terminated unexpectedly".to_string());
        }
        _ => {}
    }

    Ok(guard)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocalVpnStatus {
    pub ok: bool,
    pub device_ip: String,
    pub device_name: Option<String>,
    pub product_version: Option<String>,
    pub product_type: Option<String>,
    pub udid: Option<String>,
    pub host_id: Option<String>,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceInstalledApp {
    pub bundle_id: String,
    pub display_name: String,
    pub version: String,
    pub signer_identity: Option<String>,
    pub team_id: Option<String>,
    pub expires_at: Option<String>,
    pub hours_remaining: Option<f64>,
    pub is_expired: bool,
    pub is_free_7day: bool,
    pub status: String,
    pub profile_uuid: Option<String>,
    pub is_sideloaded: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceAppsSnapshot {
    pub ok: bool,
    pub device_name: Option<String>,
    pub product_version: Option<String>,
    pub udid: Option<String>,
    pub total_user_apps: usize,
    pub sideloaded_apps: Vec<DeviceInstalledApp>,
    pub profiles_count: usize,
    pub error: Option<String>,
}

pub fn build_tcp_provider(pairing_path: &Path, device_ip: &str) -> Result<TcpProvider, String> {
    let ip_str = if device_ip.trim().is_empty() {
        DEFAULT_LOOPBACK_VPN_IP
    } else {
        device_ip.trim()
    };
    let addr: IpAddr = ip_str
        .parse()
        .map_err(|e| format!("Invalid local VPN IP '{ip_str}': {e}"))?;

    let pairing_file = PairingFile::read_from_file(pairing_path)
        .map_err(|e| format!("Failed to load pairing file '{}': {e}", pairing_path.display()))?;

    Ok(TcpProvider {
        addr,
        scope_id: None,
        pairing_file,
        label: "SignForgeMobile".to_string(),
    })
}

/// Probe Lockdown on the local VPN interface (e.g. `10.7.0.1:62078`) with a bounded timeout.
pub async fn check_local_vpn(pairing_path: &Path, device_ip: &str) -> LocalVpnStatus {
    let effective_ip = if device_ip.trim().is_empty() {
        DEFAULT_LOOPBACK_VPN_IP.to_string()
    } else {
        device_ip.trim().to_string()
    };

    let provider = match build_tcp_provider(pairing_path, &effective_ip) {
        Ok(p) => p,
        Err(e) => {
            return LocalVpnStatus {
                ok: false,
                device_ip: effective_ip,
                device_name: None,
                product_version: None,
                product_type: None,
                udid: None,
                host_id: None,
                error: Some(e),
            };
        }
    };

    let host_id = Some(provider.pairing_file.host_id.clone());
    let fallback_udid = provider.pairing_file.udid.clone();

    let probe = tokio::time::timeout(Duration::from_secs(8), async {
        let mut lockdown = LockdownClient::connect(&provider)
            .await
            .map_err(|e| {
                format!(
                    "Cannot reach iOS Lockdown at {effective_ip}:62078 (is LocalDevVPN ON?): {}",
                    format_idevice_error(&e)
                )
            })?;

        // Probe unencrypted GetValue first so we can cleanly detect iOS 26.4+/27's subnet reset
        // (on iOS 26.4+/27, lockdownd immediately resets connections from an out-of-subnet VPN IP
        // such as 10.7.0.x or a stale Wi-Fi IP after switching networks).
        if let Err(e) = lockdown.get_value(Some("ProductVersion"), None).await {
            if is_subnet_reset_error(&e) {
                return Err(format!(
                    "iOS 26.4+/27 rejected {effective_ip} because it is outside your active Wi-Fi subnet ({}). Open LocalDevVPN -> Settings -> Network Configuration, set Tunnel IP & Device IP to two unused /32 addresses in your current Wi-Fi subnet, enable Allow Intermediate Addresses, Save & Apply, then update Device IP here.",
                    format_idevice_error(&e)
                ));
            }
        }

        lockdown
            .start_session(&provider.pairing_file)
            .await
            .map_err(|e| {
                if is_subnet_reset_error(&e) {
                    format!(
                        "iOS 26.4+/27 reset Lockdown TLS on {effective_ip} (out-of-subnet VPN IP or stale pairing: {}). Verify LocalDevVPN Tunnel/Device IPs match your current Wi-Fi /32 subnet + Allow Intermediate Addresses, or re-pair in SignForge PC.",
                        format_idevice_error(&e)
                    )
                } else {
                    format!(
                        "Lockdown TLS pairing handshake failed: {}",
                        format_idevice_error(&e)
                    )
                }
            })?;

        let device_name = lockdown
            .get_value(Some("DeviceName"), None)
            .await
            .ok()
            .and_then(|v| v.as_string().map(str::to_string));

        let product_version = lockdown
            .get_value(Some("ProductVersion"), None)
            .await
            .ok()
            .and_then(|v| v.as_string().map(str::to_string));

        let product_type = lockdown
            .get_value(Some("ProductType"), None)
            .await
            .ok()
            .and_then(|v| v.as_string().map(str::to_string));

        let udid = lockdown
            .get_value(Some("UniqueDeviceID"), None)
            .await
            .ok()
            .and_then(|v| v.as_string().map(str::to_string))
            .or(fallback_udid);

        Ok::<(Option<String>, Option<String>, Option<String>, Option<String>), String>((
            device_name,
            product_version,
            product_type,
            udid,
        ))
    })
    .await;

    match probe {
        Ok(Ok((device_name, product_version, product_type, udid))) => LocalVpnStatus {
            ok: true,
            device_ip: effective_ip,
            device_name,
            product_version,
            product_type,
            udid,
            host_id,
            error: None,
        },
        Ok(Err(e)) => LocalVpnStatus {
            ok: false,
            device_ip: effective_ip,
            device_name: None,
            product_version: None,
            product_type: None,
            udid: None,
            host_id,
            error: Some(e),
        },
        Err(_) => LocalVpnStatus {
            ok: false,
            device_ip: effective_ip.clone(),
            device_name: None,
            product_version: None,
            product_type: None,
            udid: None,
            host_id,
            error: Some(format!(
                "Timed out connecting to {effective_ip}:62078. Turn ON LocalDevVPN or StosVPN and try again."
            )),
        },
    }
}

fn classify_expiry_status(hours_remaining: Option<f64>) -> String {
    match hours_remaining {
        None => "unknown".to_string(),
        Some(h) if h <= 0.0 => "expired".to_string(),
        Some(h) if h <= 24.0 => "critical".to_string(),
        Some(h) if h <= 48.0 => "due_soon".to_string(),
        Some(_) => "healthy".to_string(),
    }
}

/// Inspect installed user apps and live provisioning profiles over the local loopback VPN.
pub async fn inspect_device_apps(pairing_path: &Path, device_ip: &str) -> DeviceAppsSnapshot {
    let status = check_local_vpn(pairing_path, device_ip).await;
    if !status.ok {
        return DeviceAppsSnapshot {
            ok: false,
            device_name: status.device_name,
            product_version: status.product_version,
            udid: status.udid,
            total_user_apps: 0,
            sideloaded_apps: Vec::new(),
            profiles_count: 0,
            error: status.error,
        };
    }

    let provider = match build_tcp_provider(pairing_path, device_ip) {
        Ok(p) => p,
        Err(e) => {
            return DeviceAppsSnapshot {
                ok: false,
                device_name: status.device_name,
                product_version: status.product_version,
                udid: status.udid,
                total_user_apps: 0,
                sideloaded_apps: Vec::new(),
                profiles_count: 0,
                error: Some(e),
            };
        }
    };

    let fetch = tokio::time::timeout(Duration::from_secs(25), async {
        // 0. Keep an active Heartbeat (Marco/Polo) session open — required on iOS 17–27 over TCP
        //    so lockdownd does not abruptly drop misagent / installation_proxy sockets.
        let _heartbeat = start_heartbeat_guard(&provider).await?;

        // 1. Read all installed provisioning profiles from misagent
        let mut profiles: Vec<ParsedProfile> = Vec::new();
        if let Ok(mut misagent) = MisagentClient::connect(&provider).await {
            if let Ok(raw_profiles) = misagent.copy_all().await {
                for raw in raw_profiles {
                    if let Ok(parsed) = parse_mobileprovision_bytes(&raw) {
                        profiles.push(parsed);
                    }
                }
            }
        }

        // 2. Query installed user applications via installation_proxy
        let mut instproxy = InstallationProxyClient::connect(&provider)
            .await
            .map_err(|e| {
                format!(
                    "Failed to connect to installation_proxy: {}",
                    format_idevice_error(&e)
                )
            })?;

        let apps_map = instproxy
            .get_apps(Some("User"), None)
            .await
            .map_err(|e| {
                format!(
                    "Failed to list installed iOS apps: {}",
                    format_idevice_error(&e)
                )
            })?;

        let total_user_apps = apps_map.len();
        let mut sideloaded: Vec<DeviceInstalledApp> = Vec::new();

        for (bundle_id, val) in apps_map {
            let Some(dict) = val.as_dictionary() else {
                continue;
            };

            let signer_identity = dict
                .get("SignerIdentity")
                .and_then(|v| v.as_string())
                .map(str::to_string);

            let display_name = dict
                .get("CFBundleDisplayName")
                .or_else(|| dict.get("CFBundleName"))
                .and_then(|v| v.as_string())
                .unwrap_or(&bundle_id)
                .to_string();

            let version = dict
                .get("CFBundleShortVersionString")
                .or_else(|| dict.get("CFBundleVersion"))
                .and_then(|v| v.as_string())
                .unwrap_or("1.0")
                .to_string();

            let is_app_store_signed = signer_identity
                .as_deref()
                .map(|s| s.contains("Apple iPhone OS Application Signing"))
                .unwrap_or(false);
            if is_app_store_signed {
                continue;
            }

            let is_dev_signed = signer_identity
                .as_deref()
                .map(|s| {
                    s.contains("Apple Development")
                        || s.contains("iPhone Developer")
                        || s.contains("iPhone Distribution")
                        || s.contains("Apple Distribution")
                })
                .unwrap_or(false);

            // Match the freshest provisioning profile (preferring exact bundle_id match over wildcard).
            // Never allow a global wildcard `*` profile alone to mark non-dev-signed apps as sideloaded!
            let mut matching: Vec<&ParsedProfile> = profiles
                .iter()
                .filter(|p| {
                    p.bundle_id_pattern
                        .as_deref()
                        .map(|pat| {
                            if pat == "*" && !is_dev_signed {
                                return false;
                            }
                            profile_matches_bundle_id(pat, &bundle_id)
                        })
                        .unwrap_or(false)
                })
                .collect();

            matching.sort_by(|a, b| {
                let a_exact = a.bundle_id_pattern.as_deref() == Some(bundle_id.as_str());
                let b_exact = b.bundle_id_pattern.as_deref() == Some(bundle_id.as_str());
                b_exact
                    .cmp(&a_exact)
                    .then_with(|| b.expires_at.cmp(&a.expires_at))
            });

            let best_profile = matching.first().copied();

            if best_profile.is_none() && !is_dev_signed {
                continue;
            }

            let hours_remaining = best_profile.and_then(|p| p.hours_remaining);
            let expires_at = best_profile.and_then(|p| p.expires_at.clone());
            let is_expired = best_profile.map(|p| p.is_expired).unwrap_or(false);
            let is_free_7day = best_profile.map(|p| p.is_free_7day).unwrap_or(false);
            let team_id = best_profile.and_then(|p| p.team_id.clone());
            let profile_uuid = best_profile.and_then(|p| p.uuid.clone());

            sideloaded.push(DeviceInstalledApp {
                bundle_id,
                display_name,
                version,
                signer_identity,
                team_id,
                expires_at,
                hours_remaining,
                is_expired,
                is_free_7day,
                status: classify_expiry_status(hours_remaining),
                profile_uuid,
                is_sideloaded: true,
            });
        }

        // Sort soonest-expiring first so urgent apps sit at the top of the 7-Day Shield
        sideloaded.sort_by(|a, b| {
            let ah = a.hours_remaining.unwrap_or(f64::INFINITY);
            let bh = b.hours_remaining.unwrap_or(f64::INFINITY);
            ah.partial_cmp(&bh)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| a.display_name.cmp(&b.display_name))
        });

        Ok::<(usize, usize, Vec<DeviceInstalledApp>), String>((
            total_user_apps,
            profiles.len(),
            sideloaded,
        ))
    })
    .await;

    match fetch {
        Ok(Ok((total_user_apps, profiles_count, sideloaded_apps))) => DeviceAppsSnapshot {
            ok: true,
            device_name: status.device_name,
            product_version: status.product_version,
            udid: status.udid,
            total_user_apps,
            sideloaded_apps,
            profiles_count,
            error: None,
        },
        Ok(Err(e)) => DeviceAppsSnapshot {
            ok: false,
            device_name: status.device_name,
            product_version: status.product_version,
            udid: status.udid,
            total_user_apps: 0,
            sideloaded_apps: Vec::new(),
            profiles_count: 0,
            error: Some(e),
        },
        Err(_) => DeviceAppsSnapshot {
            ok: false,
            device_name: status.device_name,
            product_version: status.product_version,
            udid: status.udid,
            total_user_apps: 0,
            sideloaded_apps: Vec::new(),
            profiles_count: 0,
            error: Some("Timed out inspecting device apps over local VPN.".to_string()),
        },
    }
}
