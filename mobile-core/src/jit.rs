// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

//! Pure-Rust On-Device Zero-PC JIT Enabler for iOS 17–27 via `LocalDevVPN`.
//!
//! Connects over the paired `LocalDevVPN` loopback tunnel to iOS `CoreDeviceProxy`,
//! establishes an in-process software TCP/IPv6 tunnel (`jktcp`), performs an RSD
//! handshake, launches (or attaches to) the requested bundle ID via DVT
//! `ProcessControlClient` in suspended mode, attaches via `DebugProxyClient`
//! (`vAttach;<hex_pid>`), and cleanly detaches (`D`) — leaving `CS_DEBUGGED` armed
//! in XNU so emulators and JIT runtimes run at full native ARM64 speed with zero PC.

use crate::device_ops::{
    DEFAULT_LOOPBACK_VPN_IP, build_tcp_provider, format_idevice_error, start_heartbeat_guard,
};
use idevice::{
    IdeviceService, RsdService,
    core_device_proxy::CoreDeviceProxy,
    debug_proxy::{DebugProxyClient, DebugserverCommand},
    dvt::{process_control::ProcessControlClient, remote_server::RemoteServerClient},
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::time::Duration;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JitEnableResult {
    pub ok: bool,
    pub bundle_id: String,
    pub pid: Option<u64>,
    pub method: Option<String>,
    pub detail: Option<String>,
    pub error: Option<String>,
}

/// Enable hardware JIT (`CS_DEBUGGED`) for `bundle_id` on-device over `LocalDevVPN`.
pub async fn enable_jit_on_device(
    pairing_path: &Path,
    device_ip: &str,
    bundle_id: &str,
) -> JitEnableResult {
    let clean_bid = bundle_id.trim().to_string();
    let fail = |msg: String| JitEnableResult {
        ok: false,
        bundle_id: clean_bid.clone(),
        pid: None,
        method: None,
        detail: None,
        error: Some(msg),
    };

    if clean_bid.is_empty() {
        return fail("bundle_id is required to enable JIT".to_string());
    }

    let effective_ip = if device_ip.trim().is_empty() {
        DEFAULT_LOOPBACK_VPN_IP
    } else {
        device_ip.trim()
    };

    let provider = match build_tcp_provider(pairing_path, effective_ip) {
        Ok(p) => p,
        Err(e) => return fail(e),
    };

    let bid_for_task = clean_bid.clone();
    let run = tokio::time::timeout(Duration::from_secs(20), async move {
        // Keep Heartbeat alive inside the bounded timeout so a stalled VPN never hangs indefinitely
        let _heartbeat = start_heartbeat_guard(&provider).await?;

        let proxy = CoreDeviceProxy::connect(&provider)
            .await
            .map_err(|e| format!("CoreDeviceProxy connection failed (is LocalDevVPN ON and DDI mounted?): {}", format_idevice_error(&e)))?;

        let rsd_port = proxy.tunnel_info().server_rsd_port;
        let adapter = proxy
            .create_software_tunnel()
            .map_err(|e| format!("Failed creating software RSD tunnel: {}", format_idevice_error(&e)))?;
        let mut handle = AdapterHandle::new(adapter);

        let rsd_stream = handle
            .connect(rsd_port)
            .await
            .map_err(|e| format!("Failed connecting to RSD port {rsd_port}: {e}"))?;
        let mut handshake = RsdHandshake::new(rsd_stream)
            .await
            .map_err(|e| format!("RSD handshake failed: {}", format_idevice_error(&e)))?;

        // 1. Launch app suspended via DVT ProcessControl (or attach to existing process)
        let mut remote_server = RemoteServerClient::connect_rsd(&mut handle, &mut handshake)
            .await
            .map_err(|e| format!("Failed connecting to DVT RemoteServer (ensure Developer Mode & DDI are active): {}", format_idevice_error(&e)))?;
        remote_server
            .read_message(0)
            .await
            .map_err(|e| format!("DVT handshake read failed: {}", format_idevice_error(&e)))?;

        let mut proc_ctrl = ProcessControlClient::new(&mut remote_server)
            .await
            .map_err(|e| format!("ProcessControl channel failed: {}", format_idevice_error(&e)))?;

        let pid = proc_ctrl
            .launch_app(&bid_for_task, None, None, true /* start_suspended */, false)
            .await
            .map_err(|e| format!("Failed launching '{bid_for_task}' for JIT: {}", format_idevice_error(&e)))?;

        // 2. Attach debugproxy to PID and immediately detach so CS_DEBUGGED stays armed
        let mut debug_proxy = DebugProxyClient::connect_rsd(&mut handle, &mut handshake)
            .await
            .map_err(|e| format!("Failed connecting to remote debugproxy: {}", format_idevice_error(&e)))?;

        if let Ok(Some(ack_resp)) = debug_proxy
            .send_command(DebugserverCommand::new("QStartNoAckMode".to_string(), vec![]))
            .await
        {
            if ack_resp == "OK" {
                debug_proxy.set_ack_mode(false);
            }
        }

        let attach_pkt = format!("vAttach;{pid:x}");
        let attach_resp = debug_proxy
            .send_command(DebugserverCommand::new(attach_pkt, vec![]))
            .await
            .map_err(|e| format!("debugproxy vAttach failed for PID {pid}: {}", format_idevice_error(&e)))?;

        match attach_resp.as_deref().map(str::trim) {
            Some(resp) if !resp.is_empty() && !resp.starts_with('E') => {}
            Some(resp) if resp.starts_with('E') => {
                return Err(format!("debugproxy rejected vAttach for PID {pid}: {resp}"));
            }
            _ => {
                return Err(format!("debugproxy returned empty vAttach reply for PID {pid}"));
            }
        }

        match debug_proxy
            .send_command(DebugserverCommand::new("D".to_string(), vec![]))
            .await
        {
            Ok(Some(resp)) if resp.starts_with('E') => {
                return Err(format!("debugproxy failed to detach PID {pid}: {resp}"));
            }
            Ok(_) => {}
            Err(idevice::IdeviceError::Socket(io_err))
                if matches!(
                    io_err.kind(),
                    std::io::ErrorKind::UnexpectedEof | std::io::ErrorKind::BrokenPipe
                ) =>
            {
                // debugserver occasionally closes the pipe right after processing detach
            }
            Err(e) => {
                return Err(format!(
                    "debugproxy detach failed for PID {pid}: {}",
                    format_idevice_error(&e)
                ));
            }
        }

        Ok::<u64, String>(pid)
    })
    .await;

    match run {
        Ok(Ok(pid)) => JitEnableResult {
            ok: true,
            bundle_id: clean_bid,
            pid: Some(pid),
            method: Some("zeropc_rsd_debugproxy".to_string()),
            detail: Some(format!(
                "Hardware JIT (CS_DEBUGGED) armed on PID {pid} via CoreDeviceProxy RSD and cleanly detached."
            )),
            error: None,
        },
        Ok(Err(e)) => fail(e),
        Err(_) => fail("On-device JIT timed out after 20s — verify LocalDevVPN is connected and screen is unlocked.".to_string()),
    }
}
