// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

use chrono::{DateTime, Utc};
use plist::Value;
use rustls::pki_types::{PrivateKeyDer, pem::PemObject};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParsedProfile {
    pub uuid: Option<String>,
    pub name: Option<String>,
    pub app_id_name: Option<String>,
    pub team_id: Option<String>,
    pub team_name: Option<String>,
    pub application_identifier: Option<String>,
    pub bundle_id_pattern: Option<String>,
    pub created_at: Option<String>,
    pub expires_at: Option<String>,
    pub hours_remaining: Option<f64>,
    pub is_expired: bool,
    pub is_free_7day: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingValidationResult {
    pub ok: bool,
    pub path: String,
    pub udid: Option<String>,
    pub host_id: Option<String>,
    pub system_buid: Option<String>,
    pub wifi_mac: Option<String>,
    pub has_rppairing: bool,
    pub has_escrow_bag: bool,
    pub error: Option<String>,
}

/// Extract and parse the embedded XML plist from a raw CMS/DER `.mobileprovision` payload.
pub fn parse_mobileprovision_bytes(raw: &[u8]) -> Result<ParsedProfile, String> {
    let start_marker = b"<?xml";
    let end_marker = b"</plist>";

    let start = raw
        .windows(start_marker.len())
        .position(|w| w == start_marker)
        .or_else(|| raw.windows(b"<plist".len()).position(|w| w == b"<plist"))
        .ok_or_else(|| "Provisioning profile does not contain an XML plist header".to_string())?;

    let end_rel = raw[start..]
        .windows(end_marker.len())
        .rposition(|w| w == end_marker)
        .ok_or_else(|| "Provisioning profile is missing </plist> terminator".to_string())?;

    let xml_slice = &raw[start..start + end_rel + end_marker.len()];
    let val = Value::from_reader_xml(xml_slice)
        .map_err(|e| format!("Failed to parse mobileprovision XML plist: {e}"))?;

    let dict = val
        .as_dictionary()
        .ok_or_else(|| "mobileprovision root plist is not a dictionary".to_string())?;

    let uuid = dict.get("UUID").and_then(|v| v.as_string()).map(str::to_string);
    let name = dict.get("Name").and_then(|v| v.as_string()).map(str::to_string);
    let app_id_name = dict
        .get("AppIDName")
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let team_name = dict
        .get("TeamName")
        .and_then(|v| v.as_string())
        .map(str::to_string);

    let team_id = dict
        .get("TeamIdentifier")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .and_then(|v| v.as_string())
        .map(str::to_string);

    let application_identifier = dict
        .get("Entitlements")
        .and_then(|v| v.as_dictionary())
        .and_then(|e| e.get("application-identifier"))
        .and_then(|v| v.as_string())
        .map(str::to_string);

    let bundle_id_pattern = application_identifier.as_deref().map(|app_id| {
        if let Some((_, rest)) = app_id.split_once('.') {
            rest.to_string()
        } else {
            app_id.to_string()
        }
    });

    let created_dt: Option<DateTime<Utc>> = dict
        .get("CreationDate")
        .and_then(|v| v.as_date())
        .map(|d| DateTime::<Utc>::from(std::time::SystemTime::from(d)));

    let expires_dt: Option<DateTime<Utc>> = dict
        .get("ExpirationDate")
        .and_then(|v| v.as_date())
        .map(|d| DateTime::<Utc>::from(std::time::SystemTime::from(d)));

    let now = Utc::now();
    let hours_remaining = expires_dt.map(|exp| {
        let secs = (exp - now).num_seconds() as f64;
        (secs / 3600.0 * 10.0).round() / 10.0
    });
    let is_expired = expires_dt.map(|exp| exp <= now).unwrap_or(false);

    let is_free_7day = match (created_dt, expires_dt) {
        (Some(c), Some(e)) => (e - c).num_days() <= 10,
        _ => false,
    };

    Ok(ParsedProfile {
        uuid,
        name,
        app_id_name,
        team_id,
        team_name,
        application_identifier,
        bundle_id_pattern,
        created_at: created_dt.map(|d| d.to_rfc3339()),
        expires_at: expires_dt.map(|d| d.to_rfc3339()),
        hours_remaining,
        is_expired,
        is_free_7day,
    })
}

/// Check whether a provisioning profile's `bundle_id_pattern` matches a target bundle identifier.
pub fn profile_matches_bundle_id(pattern: &str, bundle_id: &str) -> bool {
    if pattern == "*" || pattern == bundle_id {
        return true;
    }
    if let Some(prefix) = pattern.strip_suffix('*') {
        return bundle_id.starts_with(prefix);
    }
    false
}

/// Offline validation of an iOS `.mobiledevicepairing` plist file.
pub fn validate_pairing_file(path: &Path) -> PairingValidationResult {
    let path_str = path.to_string_lossy().into_owned();
    let bytes = match std::fs::read(path) {
        Ok(b) => b,
        Err(e) => {
            return PairingValidationResult {
                ok: false,
                path: path_str,
                udid: None,
                host_id: None,
                system_buid: None,
                wifi_mac: None,
                has_rppairing: false,
                has_escrow_bag: false,
                error: Some(format!("Cannot read pairing file: {e}")),
            };
        }
    };

    // Validate through idevice::pairing_file::PairingFile so TLS cert/key parsing is guaranteed valid
    let parsed_idevice = idevice::pairing_file::PairingFile::from_bytes(&bytes);
    let plist_dict = Value::from_reader(std::io::Cursor::new(&bytes))
        .ok()
        .and_then(|v| v.into_dictionary());

    let has_rppairing = plist_dict
        .as_ref()
        .map(|d| {
            d.contains_key("remote_unlock_host_key")
                || d.contains_key("RemoteUnlockHostKey")
                || (d.contains_key("public_key") && d.contains_key("private_key"))
        })
        .unwrap_or(false);

    match parsed_idevice {
        Ok(pf) => {
            if pf.host_private_key.is_empty()
                || pf.host_certificate.is_empty()
                || pf.root_certificate.is_empty()
                || pf.device_certificate.is_empty()
            {
                return PairingValidationResult {
                    ok: false,
                    path: path_str,
                    udid: pf.udid.clone(),
                    host_id: Some(pf.host_id.clone()),
                    system_buid: Some(pf.system_buid.clone()),
                    wifi_mac: Some(pf.wifi_mac_address.clone()),
                    has_rppairing,
                    has_escrow_bag: pf.escrow_bag.is_some(),
                    error: Some(
                        "Pairing file is missing required TLS certificate or private key material."
                            .to_string(),
                    ),
                };
            }
            // Note: with idevice's `rustls` feature, `PairingFile::from_bytes` has already parsed
            // `host_certificate`, `root_certificate`, and `device_certificate` from PEM into
            // binary ASN.1 DER (`CertificateDer`). Validate `host_private_key` through the exact
            // same `PrivateKeyDer::from_pem_slice` parser that idevice's TLS stack uses.
            if PrivateKeyDer::from_pem_slice(&pf.host_private_key).is_err() {
                return PairingValidationResult {
                    ok: false,
                    path: path_str,
                    udid: pf.udid.clone(),
                    host_id: Some(pf.host_id.clone()),
                    system_buid: Some(pf.system_buid.clone()),
                    wifi_mac: Some(pf.wifi_mac_address.clone()),
                    has_rppairing,
                    has_escrow_bag: pf.escrow_bag.is_some(),
                    error: Some(
                        "Pairing file contains an invalid or corrupted host private key."
                            .to_string(),
                    ),
                };
            }
            PairingValidationResult {
                ok: true,
                path: path_str,
                udid: pf.udid.clone(),
                host_id: Some(pf.host_id.clone()),
                system_buid: Some(pf.system_buid.clone()),
                wifi_mac: Some(pf.wifi_mac_address.clone()),
                has_rppairing,
                has_escrow_bag: pf.escrow_bag.is_some(),
                error: None,
            }
        }
        Err(e) => PairingValidationResult {
            ok: false,
            path: path_str,
            udid: None,
            host_id: None,
            system_buid: None,
            wifi_mac: None,
            has_rppairing,
            has_escrow_bag: false,
            error: Some(format!("Invalid pairing file format: {e}")),
        },
    }
}
