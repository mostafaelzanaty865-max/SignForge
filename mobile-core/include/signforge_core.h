#ifndef SIGNFORGE_CORE_H
#define SIGNFORGE_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Initialize the SignForge Mobile Rust engine (crypto provider, Tokio runtime, storage directory).
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_init(const char *data_dir);

/**
 * Return engine version and capabilities JSON string.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_version(void);

/**
 * Validate a .mobiledevicepairing file offline and extract its UDID / HostID / SystemBUID / RPPairing flags.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_validate_pairing_file(const char *pairing_path);

/**
 * Probe the local loopback VPN (LocalDevVPN / StosVPN at 10.7.0.1) via Lockdown over TCP.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_check_local_vpn(const char *pairing_path, const char *device_ip);

/**
 * Inspect installed user apps and provisioning profiles via InstallationProxy + Misagent over local VPN.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_inspect_device_apps(const char *pairing_path, const char *device_ip);

/**
 * Inspect an .ipa archive on-device (extracts Info.plist, Mach-O architectures, extensions, special app, and uncrushed PNG icon).
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_inspect_ipa(const char *ipa_path);

/**
 * Patch / clone an .ipa archive on-device (rename, clone Bundle ID, version/MinOS override, Files sharing, strip PlugIns/Watch).
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_patch_ipa(const char *request_json);

/**
 * Uncrush an Apple CgBI PNG file on disk into standard RGBA PNG base64 JSON: {"ok": true, "png_b64": "..."}.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_uncrush_png_file(const char *png_path);

/**
 * Probe a JSON array of Anisette v3 mirror URLs concurrently and return sorted latency diagnostics.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_probe_anisette(const char *urls_json);

/**
 * Start an asynchronous on-device sign + install job.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_start_sideload(const char *request_json);

/**
 * Poll current status, progress (0..100), stage, logs, error, and any pending 2FA challenge for a job.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_get_job(const char *job_id);

/**
 * Submit a user 2FA decision for a job currently in stage "awaiting_2fa".
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_submit_2fa(const char *job_id, const char *response_json);

/**
 * Request cancellation of an active sideload job (including jobs waiting for 2FA).
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_cancel_job(const char *job_id);

/**
 * Delete cached Apple GrandSlam SPD session file(s) from the SignForge data directory.
 * Pass NULL or empty string to clear all cached Apple sessions.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_clear_credentials_cache(const char *apple_id);

/**
 * Arm hardware JIT (CS_DEBUGGED) on-device over LocalDevVPN via CoreDeviceProxy RSD + debugproxy.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_enable_jit(const char *pairing_path, const char *device_ip, const char *bundle_id);

/**
 * Free a string previously returned by any sf_* function.
 */
void sf_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* SIGNFORGE_CORE_H */
