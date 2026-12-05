// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

//! SignForge v2.1 Standalone Pure-Rust CLI (`signforge-cli`).
//!
//! Zero-Python, instant-startup native binary sharing 100% of `signforge-core`:
//! - `signforge-cli version`
//! - `signforge-cli inspect <app.ipa>`
//! - `signforge-cli inject <app.ipa> <tweak.deb|tweak.dylib> <out.ipa>`
//! - `signforge-cli patch <app.ipa> <out.ipa> [--name ...] [--bundle-id ...] [--version ...] [--min-os ...] [--file-sharing] [--strip-plugins] [--strip-watch]`
//! - `signforge-cli anisette-bench [url1 url2 ...]`
//! - `signforge-cli jit <pairing.mobiledevicepairing> <device_ip> <bundle_id>`

use serde_json::json;
use signforge_core::ipa_inspector::{
    PatchIpaRequest, inspect_ipa, patch_ipa, probe_anisette_servers,
};
use signforge_core::jit::enable_jit_on_device;
use std::path::Path;
use std::process::ExitCode;

fn print_usage() {
    eprintln!(
        "SignForge CLI v{} (Pure Rust Engine — zero Python)\n\n\
         USAGE:\n\
           signforge-cli version\n\
           signforge-cli inspect <app.ipa>\n\
           signforge-cli inject <app.ipa> <tweak.deb|tweak.dylib> <out.ipa>\n\
           signforge-cli patch <app.ipa> <out.ipa> [--name NAME] [--bundle-id BID] [--version VER] [--min-os OS] [--file-sharing] [--remove-devices] [--strip-plugins] [--strip-watch] [--tweak PATH]...\n\
           signforge-cli anisette-bench [url1 url2 ...]\n\
           signforge-cli jit <pairing.mobiledevicepairing> <device_ip> <bundle_id>\n",
        env!("CARGO_PKG_VERSION")
    );
}

fn main() -> ExitCode {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 {
        print_usage();
        return ExitCode::from(2);
    }

    match args[1].as_str() {
        "help" | "--help" | "-h" => {
            print_usage();
            ExitCode::SUCCESS
        }
        "version" | "--version" | "-V" => {
            println!(
                "{}",
                serde_json::to_string_pretty(&json!({
                    "name": "signforge-cli",
                    "version": env!("CARGO_PKG_VERSION"),
                    "engine": "signforge-core (pure-rust, zero-openssl, zero-python)",
                    "capabilities": [
                        "ipa-inspect",
                        "cgbi-uncrush",
                        "macho-tweak-injector (.dylib/.deb gz+xz+lzma+zst)",
                        "zeropc-rsd-jit",
                        "anisette-v3-benchmark"
                    ]
                }))
                .unwrap()
            );
            ExitCode::SUCCESS
        }
        "inspect" => {
            if args.len() < 3 {
                eprintln!("Error: missing <app.ipa>");
                return ExitCode::from(2);
            }
            let res = inspect_ipa(Path::new(&args[2]));
            println!("{}", serde_json::to_string_pretty(&res).unwrap());
            if res.ok { ExitCode::SUCCESS } else { ExitCode::FAILURE }
        }
        "inject" => {
            if args.len() < 5 {
                eprintln!("Usage: signforge-cli inject <app.ipa> <tweak.deb|tweak.dylib> <out.ipa>");
                return ExitCode::from(2);
            }
            let req = PatchIpaRequest {
                source_path: args[2].clone(),
                output_path: args[4].clone(),
                display_name: None,
                bundle_id: None,
                version: None,
                minimum_os_version: None,
                enable_file_sharing: false,
                remove_supported_devices: false,
                strip_plugins: false,
                strip_watch: false,
                inject_tweak_paths: vec![args[3].clone()],
            };
            let res = patch_ipa(&req);
            println!("{}", serde_json::to_string_pretty(&res).unwrap());
            if res.ok { ExitCode::SUCCESS } else { ExitCode::FAILURE }
        }
        "patch" => {
            if args.len() < 4 {
                eprintln!("Usage: signforge-cli patch <app.ipa> <out.ipa> [flags...]");
                return ExitCode::from(2);
            }
            let mut req = PatchIpaRequest {
                source_path: args[2].clone(),
                output_path: args[3].clone(),
                display_name: None,
                bundle_id: None,
                version: None,
                minimum_os_version: None,
                enable_file_sharing: false,
                remove_supported_devices: false,
                strip_plugins: false,
                strip_watch: false,
                inject_tweak_paths: Vec::new(),
            };
            let mut i = 4usize;
            while i < args.len() {
                match args[i].as_str() {
                    flag @ ("--name" | "--bundle-id" | "--version" | "--min-os" | "--tweak") => {
                        if i + 1 >= args.len() {
                            eprintln!("Error: {flag} requires a value");
                            return ExitCode::from(2);
                        }
                        let val = args[i + 1].clone();
                        match flag {
                            "--name" => req.display_name = Some(val),
                            "--bundle-id" => req.bundle_id = Some(val),
                            "--version" => req.version = Some(val),
                            "--min-os" => req.minimum_os_version = Some(val),
                            "--tweak" => req.inject_tweak_paths.push(val),
                            _ => unreachable!(),
                        }
                        i += 2;
                    }
                    "--file-sharing" => {
                        req.enable_file_sharing = true;
                        i += 1;
                    }
                    "--remove-devices" => {
                        req.remove_supported_devices = true;
                        i += 1;
                    }
                    "--strip-plugins" => {
                        req.strip_plugins = true;
                        i += 1;
                    }
                    "--strip-watch" => {
                        req.strip_watch = true;
                        i += 1;
                    }
                    other => {
                        eprintln!("Unknown flag: {other}");
                        return ExitCode::from(2);
                    }
                }
            }
            let res = patch_ipa(&req);
            println!("{}", serde_json::to_string_pretty(&res).unwrap());
            if res.ok { ExitCode::SUCCESS } else { ExitCode::FAILURE }
        }
        "anisette-bench" => {
            let urls: Vec<String> = if args.len() > 2 {
                args[2..].to_vec()
            } else {
                vec![
                    "https://ani.jkcoxson.com".to_string(),
                    "https://new.ani.sidestore.io".to_string(),
                    "https://mac-ani.jkcoxson.com".to_string(),
                ]
            };
            let rt = tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .build()
                .expect("tokio runtime");
            let probes = rt.block_on(probe_anisette_servers(urls));
            println!("{}", serde_json::to_string_pretty(&probes).unwrap());
            if probes.iter().any(|p| p.online) {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
        "jit" => {
            if args.len() < 5 {
                eprintln!("Usage: signforge-cli jit <pairing.mobiledevicepairing> <device_ip> <bundle_id>");
                return ExitCode::from(2);
            }
            let rt = tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .build()
                .expect("tokio runtime");
            let res = rt.block_on(enable_jit_on_device(Path::new(&args[2]), &args[3], &args[4]));
            println!("{}", serde_json::to_string_pretty(&res).unwrap());
            if res.ok { ExitCode::SUCCESS } else { ExitCode::FAILURE }
        }
        _ => {
            print_usage();
            ExitCode::from(2)
        }
    }
}
