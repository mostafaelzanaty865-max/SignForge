#ifndef SIGNFORGE_CORE_H
#define SIGNFORGE_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Initialize the SignForge Mobile Rust engine (crypto provider, Tokio runtime, storage directory).
 * Returns a newly allocated UTF-8 JSON string: {"ok": true, "version": "...", "data_dir": "..."}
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
 * Returns JSON: {"ok": true, "device_name": "...", "product_version": "...", "udid": "...", ...}
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_check_local_vpn(const char *pairing_path, const char *device_ip);

/**
 * Inspect installed user apps and provisioning profiles via InstallationProxy + Misagent over local VPN.
 * Computes live 7-Day Shield expiry timestamps and hours remaining with zero PC required.
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_inspect_device_apps(const char *pairing_path, const char *device_ip);

/**
 * Start an asynchronous on-device sign + install job.
 * request_json schema:
 * {
 *   "ipa_path": "/path/to/app.ipa",
 *   "pairing_path": "/path/to/ALTPairingFile.mobiledevicepairing",
 *   "device_ip": "10.7.0.1",
 *   "apple_id": "user@example.com",
 *   "apple_password": "...",
 *   "anisette_url": "https://ani.jkcoxson.com",
 *   "anisette_serial": "signforge-mobile",
 *   "increased_memory_limit": false,
 *   "machine_name": "SignForge Mobile"
 * }
 * Returns JSON: {"ok": true, "job_id": "..."}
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
 * response_json schema:
 * {
 *   "action": "code" | "sms" | "device" | "resend" | "cancel",
 *   "code": "123456",
 *   "phone_id": 1
 * }
 * Caller must release the returned pointer with sf_free_string().
 */
char *sf_submit_2fa(const char *job_id, const char *response_json);

/**
 * Free a string previously returned by any sf_* function.
 */
void sf_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* SIGNFORGE_CORE_H */
