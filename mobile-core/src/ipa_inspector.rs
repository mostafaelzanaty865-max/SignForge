// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use flate2::{
    Compression,
    read::DeflateDecoder,
    write::ZlibEncoder,
};
use plist::Value;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{Cursor, Read, Write};
use std::path::Path;
use std::time::{Duration, Instant};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

const PNG_SIGNATURE: &[u8; 8] = b"\x89PNG\r\n\x1a\n";
const MAX_PLIST_BYTES: usize = 8 * 1024 * 1024;
const MAX_ICON_PNG_BYTES: usize = 16 * 1024 * 1024;
const MAX_CGBI_INPUT_BYTES: usize = 32 * 1024 * 1024;

fn read_limited<R: Read>(reader: &mut R, max_bytes: usize) -> Result<Vec<u8>, String> {
    let mut buf = Vec::new();
    reader
        .take((max_bytes as u64).saturating_add(1))
        .read_to_end(&mut buf)
        .map_err(|e| e.to_string())?;
    if buf.len() > max_bytes {
        return Err(format!("Entry exceeds safety size limit ({max_bytes} bytes)"));
    }
    Ok(buf)
}

fn read_up_to<R: Read>(reader: &mut R, max_bytes: usize) -> Vec<u8> {
    let mut buf = vec![0u8; max_bytes];
    let mut total = 0usize;
    while total < max_bytes {
        match reader.read(&mut buf[total..]) {
            Ok(0) => break,
            Ok(n) => total += n,
            Err(_) => break,
        }
    }
    buf.truncate(total);
    buf
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IpaInspectResult {
    pub ok: bool,
    pub file_name: String,
    pub file_size_bytes: u64,
    pub display_name: Option<String>,
    pub bundle_id: Option<String>,
    pub version: Option<String>,
    pub build_number: Option<String>,
    pub minimum_os_version: Option<String>,
    pub executable: Option<String>,
    pub architectures: Vec<String>,
    pub frameworks: Vec<String>,
    pub plugins: Vec<String>,
    pub app_extensions_count: usize,
    pub has_watch_app: bool,
    pub estimated_app_ids_needed: usize,
    pub file_sharing_enabled: bool,
    pub special_app: Option<String>,
    pub icon_b64: Option<String>,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PatchIpaRequest {
    pub source_path: String,
    pub output_path: String,
    pub display_name: Option<String>,
    pub bundle_id: Option<String>,
    pub version: Option<String>,
    pub minimum_os_version: Option<String>,
    #[serde(default)]
    pub enable_file_sharing: bool,
    #[serde(default)]
    pub remove_supported_devices: bool,
    #[serde(default)]
    pub strip_plugins: bool,
    #[serde(default)]
    pub strip_watch: bool,
    #[serde(default)]
    pub inject_tweak_paths: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PatchIpaResult {
    pub ok: bool,
    pub output_path: String,
    pub applied_patches: Vec<String>,
    pub output_size_bytes: u64,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AnisetteProbeResult {
    pub url: String,
    pub online: bool,
    pub latency_ms: u64,
    pub status_code: Option<u16>,
    pub detail: String,
}

// MARK: - Pure-Rust Apple CgBI PNG Uncrusher

fn paeth(a: u8, b: u8, c: u8) -> u8 {
    let a_i = a as i32;
    let b_i = b as i32;
    let c_i = c as i32;
    let p = a_i + b_i - c_i;
    let pa = (p - a_i).abs();
    let pb = (p - b_i).abs();
    let pc = (p - c_i).abs();
    if pa <= pb && pa <= pc {
        a
    } else if pb <= pc {
        b
    } else {
        c
    }
}

fn make_png_chunk(chunk_type: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(12 + data.len());
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(chunk_type);
    out.extend_from_slice(data);
    let mut hasher = crc32fast::Hasher::new();
    hasher.update(chunk_type);
    hasher.update(data);
    out.extend_from_slice(&hasher.finalize().to_be_bytes());
    out
}

/// Convert an Apple CgBI-crushed iOS PNG into a standard RFC 2083 RGBA PNG.
/// Standard PNGs are returned unchanged.
pub fn uncrush_cgbi_png(raw: &[u8]) -> Option<Vec<u8>> {
    if raw.len() < 33 || raw.len() > MAX_CGBI_INPUT_BYTES || &raw[..8] != PNG_SIGNATURE {
        return None;
    }

    let mut pos = 8usize;
    let mut is_cgbi = false;
    let mut ihdr: Option<Vec<u8>> = None;
    let mut idat = Vec::new();
    let mut extra_chunks: Vec<([u8; 4], Vec<u8>)> = Vec::new();

    while pos + 12 <= raw.len() {
        let len = u32::from_be_bytes([raw[pos], raw[pos + 1], raw[pos + 2], raw[pos + 3]]) as usize;
        let ctype: [u8; 4] = [raw[pos + 4], raw[pos + 5], raw[pos + 6], raw[pos + 7]];
        let data_start = pos + 8;
        let data_end = data_start.checked_add(len)?;
        if data_end + 4 > raw.len() {
            break;
        }
        let chunk_data = &raw[data_start..data_end];
        pos = data_end + 4;

        match &ctype {
            b"CgBI" => is_cgbi = true,
            b"IHDR" => ihdr = Some(chunk_data.to_vec()),
            b"IDAT" => idat.extend_from_slice(chunk_data),
            b"IEND" => break,
            b"iDOT" => {} // Apple proprietary animation/tile hint; drop
            _ => extra_chunks.push((ctype, chunk_data.to_vec())),
        }
    }

    if !is_cgbi {
        return Some(raw.to_vec());
    }

    let ihdr_bytes = ihdr?;
    if ihdr_bytes.len() != 13
        || ihdr_bytes[10] != 0
        || ihdr_bytes[11] != 0
        || ihdr_bytes[12] != 0
    {
        return None;
    }
    let width = u32::from_be_bytes([ihdr_bytes[0], ihdr_bytes[1], ihdr_bytes[2], ihdr_bytes[3]]) as usize;
    let height = u32::from_be_bytes([ihdr_bytes[4], ihdr_bytes[5], ihdr_bytes[6], ihdr_bytes[7]]) as usize;
    let bit_depth = ihdr_bytes[8];
    let color_type = ihdr_bytes[9];

    // Guard against absurd dimensions or unsupported bit depths
    if width == 0 || height == 0 || width > 4096 || height > 4096 || bit_depth != 8 {
        return None;
    }
    let bpp: usize = match color_type {
        6 => 4, // RGBA
        2 => 3, // RGB
        _ => return None,
    };

    let stride = width.checked_mul(bpp)?;
    let expected = height.checked_mul(stride.checked_add(1)?)?;
    // Hard cap uncompressed RGBA image at 64 MiB and bound the raw deflate stream
    // so a maliciously crafted CgBI IDAT deflate bomb cannot OOM the iPhone.
    if expected > 64 * 1024 * 1024 {
        return None;
    }

    // CgBI IDAT uses raw deflate (no zlib header)
    let mut inflater = DeflateDecoder::new(Cursor::new(&idat)).take((expected as u64).saturating_add(1));
    let mut inflated = Vec::with_capacity(expected.min(1024 * 1024));
    inflater.read_to_end(&mut inflated).ok()?;
    if inflated.len() < expected || inflated.len() > expected {
        return None;
    }

    let mut prev = vec![0u8; stride];
    let mut reencoded = Vec::with_capacity(expected);
    let mut src_pos = 0usize;

    for _ in 0..height {
        let flt = inflated[src_pos];
        src_pos += 1;
        let mut row = inflated[src_pos..src_pos + stride].to_vec();
        src_pos += stride;

        match flt {
            0 => {}
            1 => {
                for i in bpp..stride {
                    row[i] = row[i].wrapping_add(row[i - bpp]);
                }
            }
            2 => {
                for i in 0..stride {
                    row[i] = row[i].wrapping_add(prev[i]);
                }
            }
            3 => {
                for i in 0..stride {
                    let left = if i >= bpp { row[i - bpp] as u16 } else { 0 };
                    let up = prev[i] as u16;
                    row[i] = row[i].wrapping_add(((left + up) >> 1) as u8);
                }
            }
            4 => {
                for i in 0..stride {
                    let left = if i >= bpp { row[i - bpp] } else { 0 };
                    let up = prev[i];
                    let up_left = if i >= bpp { prev[i - bpp] } else { 0 };
                    row[i] = row[i].wrapping_add(paeth(left, up, up_left));
                }
            }
            _ => return None,
        }

        prev.copy_from_slice(&row);

        // Convert BGRA -> RGBA and un-premultiply alpha
        let mut out_row = row;
        if bpp == 4 {
            for px in out_row.chunks_exact_mut(4) {
                let b_ch = px[0];
                let g_ch = px[1];
                let r_ch = px[2];
                let a_ch = px[3];
                if a_ch == 0 {
                    px[0] = 0;
                    px[1] = 0;
                    px[2] = 0;
                    px[3] = 0;
                } else if a_ch == 255 {
                    px[0] = r_ch;
                    px[1] = g_ch;
                    px[2] = b_ch;
                    px[3] = 255;
                } else {
                    let a32 = a_ch as u32;
                    px[0] = (((r_ch as u32) * 255 + a32 / 2) / a32).min(255) as u8;
                    px[1] = (((g_ch as u32) * 255 + a32 / 2) / a32).min(255) as u8;
                    px[2] = (((b_ch as u32) * 255 + a32 / 2) / a32).min(255) as u8;
                    px[3] = a_ch;
                }
            }
        } else if bpp == 3 {
            for px in out_row.chunks_exact_mut(3) {
                px.swap(0, 2);
            }
        }

        reencoded.push(0); // filter None
        reencoded.extend_from_slice(&out_row);
    }

    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(&reencoded).ok()?;
    let zlib_idat = encoder.finish().ok()?;

    let mut png = Vec::with_capacity(zlib_idat.len() + 128);
    png.extend_from_slice(PNG_SIGNATURE);
    png.extend_from_slice(&make_png_chunk(b"IHDR", &ihdr_bytes));
    for (ct, cd) in extra_chunks {
        png.extend_from_slice(&make_png_chunk(&ct, &cd));
    }
    png.extend_from_slice(&make_png_chunk(b"IDAT", &zlib_idat));
    png.extend_from_slice(&make_png_chunk(b"IEND", &[]));
    Some(png)
}

pub fn uncrush_png_file_to_b64(path: &Path) -> Result<String, String> {
    let meta = std::fs::metadata(path)
        .map_err(|e| format!("Cannot stat PNG '{}': {e}", path.display()))?;
    if meta.len() > MAX_CGBI_INPUT_BYTES as u64 {
        return Err("PNG file exceeds 32 MB safety limit".to_string());
    }
    let raw = std::fs::read(path).map_err(|e| format!("Cannot read PNG '{}': {e}", path.display()))?;
    let clean = uncrush_cgbi_png(&raw).ok_or_else(|| "Unsupported or corrupted PNG file".to_string())?;
    Ok(B64.encode(&clean))
}

// MARK: - Mach-O Architecture Parser

fn format_macho_cpu(cputype: u32, cpusubtype: u32) -> String {
    if cputype == 0x0100_000C && (cpusubtype & 0x00FF_FFFF) == 2 {
        return "arm64e".to_string();
    }
    match cputype {
        0x0100_000C => "arm64".to_string(),
        0x0200_000C => "arm64_32".to_string(),
        0x0000_000C => "armv7".to_string(),
        0x0100_0007 => "x86_64".to_string(),
        0x0000_0007 => "i386".to_string(),
        other => format!("0x{other:x}"),
    }
}

fn parse_macho_architectures(header: &[u8]) -> Vec<String> {
    let mut arches = Vec::new();
    if header.len() < 12 {
        return arches;
    }
    let magic_be = u32::from_be_bytes([header[0], header[1], header[2], header[3]]);
    let magic_le = u32::from_le_bytes([header[0], header[1], header[2], header[3]]);

    if magic_le == 0xFEED_FACF || magic_le == 0xFEED_FACE {
        let cpu = u32::from_le_bytes([header[4], header[5], header[6], header[7]]);
        let sub = u32::from_le_bytes([header[8], header[9], header[10], header[11]]);
        arches.push(format_macho_cpu(cpu, sub));
    } else if magic_be == 0xCAFE_BABE || magic_be == 0xCAFE_BABF {
        let nfat = u32::from_be_bytes([header[4], header[5], header[6], header[7]]) as usize;
        let stride = if magic_be == 0xCAFE_BABF { 32 } else { 20 };
        for i in 0..nfat.min(16) {
            let off = 8 + i * stride;
            if off + 8 > header.len() {
                break;
            }
            let cpu = u32::from_be_bytes([header[off], header[off + 1], header[off + 2], header[off + 3]]);
            let sub = u32::from_be_bytes([header[off + 4], header[off + 5], header[off + 6], header[off + 7]]);
            let name = format_macho_cpu(cpu, sub);
            if !arches.contains(&name) {
                arches.push(name);
            }
        }
    }
    arches
}

// MARK: - IPA Inspector

fn find_app_prefix(names: &[String]) -> Option<String> {
    let mut candidates: BTreeSet<String> = BTreeSet::new();
    for n in names {
        let parts: Vec<&str> = n.split('/').collect();
        if parts.len() >= 2
            && parts[0] == "Payload"
            && parts[1].ends_with(".app")
            && !parts[1].starts_with("._")
        {
            candidates.insert(format!("Payload/{}/", parts[1]));
        }
    }
    candidates
        .iter()
        .find(|p| names.iter().any(|n| n == &format!("{p}Info.plist")))
        .cloned()
        .or_else(|| candidates.into_iter().next())
}

pub fn inspect_ipa(ipa_path: &Path) -> IpaInspectResult {
    let file_name = ipa_path
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| "app.ipa".to_string());

    let fail = |msg: String| IpaInspectResult {
        ok: false,
        file_name: file_name.clone(),
        file_size_bytes: 0,
        display_name: None,
        bundle_id: None,
        version: None,
        build_number: None,
        minimum_os_version: None,
        executable: None,
        architectures: Vec::new(),
        frameworks: Vec::new(),
        plugins: Vec::new(),
        app_extensions_count: 0,
        has_watch_app: false,
        estimated_app_ids_needed: 1,
        file_sharing_enabled: false,
        special_app: None,
        icon_b64: None,
        error: Some(msg),
    };

    let meta = match std::fs::metadata(ipa_path) {
        Ok(m) => m,
        Err(e) => return fail(format!("Cannot stat IPA: {e}")),
    };
    let file_size_bytes = meta.len();

    let fp = match File::open(ipa_path) {
        Ok(f) => f,
        Err(e) => return fail(format!("Cannot open IPA: {e}")),
    };
    let mut archive = match ZipArchive::new(fp) {
        Ok(a) => a,
        Err(e) => return fail(format!("Invalid IPA zip archive: {e}")),
    };

    let mut names = Vec::with_capacity(archive.len());
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            names.push(entry.name().to_string());
        }
    }

    let Some(app_prefix) = find_app_prefix(&names) else {
        return fail("IPA archive does not contain a Payload/*.app bundle".to_string());
    };

    let info_entry_name = format!("{app_prefix}Info.plist");
    let info_bytes = match archive.by_name(&info_entry_name) {
        Ok(mut f) => match read_limited(&mut f, MAX_PLIST_BYTES) {
            Ok(buf) => buf,
            Err(e) => return fail(format!("Failed reading Info.plist: {e}")),
        },
        Err(e) => return fail(format!("Missing Info.plist in IPA: {e}")),
    };

    let plist_val = match Value::from_reader(Cursor::new(&info_bytes)) {
        Ok(v) => v,
        Err(e) => return fail(format!("Failed parsing Info.plist: {e}")),
    };
    let Some(dict) = plist_val.as_dictionary() else {
        return fail("Info.plist root is not a dictionary".to_string());
    };

    let display_name = dict
        .get("CFBundleDisplayName")
        .or_else(|| dict.get("CFBundleName"))
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let bundle_id = dict
        .get("CFBundleIdentifier")
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let version = dict
        .get("CFBundleShortVersionString")
        .or_else(|| dict.get("CFBundleVersion"))
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let build_number = dict
        .get("CFBundleVersion")
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let minimum_os_version = dict
        .get("MinimumOSVersion")
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let executable = dict
        .get("CFBundleExecutable")
        .and_then(|v| v.as_string())
        .map(str::to_string);
    let file_sharing_enabled = dict
        .get("UIFileSharingEnabled")
        .and_then(|v| v.as_boolean())
        .unwrap_or(false);

    // Inspect main Mach-O executable header (full-read loop up to 520 bytes to cover 16 fat arches)
    let mut architectures = Vec::new();
    if let Some(ref exec_name) = executable {
        let exec_path = format!("{app_prefix}{exec_name}");
        if let Ok(mut f) = archive.by_name(&exec_path) {
            let hdr = read_up_to(&mut f, 520);
            architectures = parse_macho_architectures(&hdr);
        }
    }

    // Collect frameworks, plugins, watch app & special app detection
    let mut frameworks_set: BTreeSet<String> = BTreeSet::new();
    let mut plugins_set: BTreeSet<String> = BTreeSet::new();
    let mut has_watch_app = false;
    let mut icon_candidates: Vec<(usize, String)> = Vec::new();

    let fw_prefix = format!("{app_prefix}Frameworks/");
    let plug_prefix = format!("{app_prefix}PlugIns/");
    let watch_prefix = format!("{app_prefix}Watch/");

    let mut special_app: Option<String> = match bundle_id.as_deref() {
        Some(b) if b.starts_with("com.signforge.mobile") => Some("signforge_mobile".to_string()),
        Some(b) if b.starts_with("com.SideStore.SideStore") => Some("sidestore".to_string()),
        Some(b) if b.starts_with("com.kdt.livecontainer") => Some("livecontainer".to_string()),
        _ => None,
    };

    let mut plist_icon_prefixes: Vec<String> = Vec::new();
    if let Some(icons_dict) = dict.get("CFBundleIcons").and_then(|v| v.as_dictionary()) {
        if let Some(primary) = icons_dict.get("CFBundlePrimaryIcon").and_then(|v| v.as_dictionary()) {
            if let Some(files) = primary.get("CFBundleIconFiles").and_then(|v| v.as_array()) {
                for item in files {
                    if let Some(s) = item.as_string() {
                        plist_icon_prefixes.push(s.to_lowercase());
                    }
                }
            }
        }
    }

    for n in &names {
        if let Some(rest) = n.strip_prefix(&fw_prefix) {
            if let Some(first) = rest.split('/').next() {
                if first.ends_with(".framework") || first.ends_with(".dylib") {
                    frameworks_set.insert(first.to_string());
                }
            }
        } else if let Some(rest) = n.strip_prefix(&plug_prefix) {
            if let Some(first) = rest.split('/').next() {
                if first.ends_with(".appex") {
                    plugins_set.insert(first.to_string());
                }
            }
        } else if n.starts_with(&watch_prefix) {
            has_watch_app = true;
        } else if let Some(rest) = n.strip_prefix(&app_prefix) {
            if !rest.contains('/') && rest.to_lowercase().ends_with(".png") {
                let low = rest.to_lowercase();
                let matches_plist = plist_icon_prefixes.iter().any(|p| low.starts_with(p));
                if matches_plist || low.contains("appicon") || low.contains("icon") {
                    let base_bonus = if matches_plist { 100 } else { 0 };
                    let score = base_bonus
                        + if low.contains("@3x") {
                            300
                        } else if low.contains("60x60@2x") || low.contains("76x76@2x") {
                            250
                        } else if low.contains("@2x") {
                            200
                        } else {
                            100
                        };
                    icon_candidates.push((score, n.clone()));
                }
            }
        }
    }

    // Check embedded frameworks for SignForge All-in-One or SideStore+LiveContainer
    for fw in &frameworks_set {
        if fw.ends_with(".framework") {
            let fw_plist_path = format!("{fw_prefix}{fw}/Info.plist");
            if let Ok(mut f) = archive.by_name(&fw_plist_path) {
                if let Ok(buf) = read_limited(&mut f, 2 * 1024 * 1024) {
                    if let Ok(v) = Value::from_reader(Cursor::new(&buf)) {
                        if let Some(d) = v.as_dictionary() {
                            if d.get("SFSignForgeEmbedded").and_then(|x| x.as_boolean()) == Some(true) {
                                special_app = Some("signforge_allinone".to_string());
                                break;
                            }
                            if d.get("CFBundleIdentifier")
                                .and_then(|x| x.as_string())
                                .map(|s| s.starts_with("com.SideStore.SideStore"))
                                .unwrap_or(false)
                            {
                                special_app = Some("sidestore_lc".to_string());
                            }
                        }
                    }
                }
            }
        }
    }

    // Extract & uncrush best PNG icon
    icon_candidates.sort_by(|a, b| b.0.cmp(&a.0));
    let mut icon_b64: Option<String> = None;
    for (_, path_in_zip) in icon_candidates.into_iter().take(4) {
        if let Ok(mut f) = archive.by_name(&path_in_zip) {
            if let Ok(raw_png) = read_limited(&mut f, MAX_ICON_PNG_BYTES) {
                if let Some(clean_png) = uncrush_cgbi_png(&raw_png) {
                    icon_b64 = Some(B64.encode(&clean_png));
                    break;
                }
            }
        }
    }

    let app_extensions_count = plugins_set.len();
    let estimated_app_ids_needed = 1 + app_extensions_count + usize::from(has_watch_app);

    IpaInspectResult {
        ok: true,
        file_name,
        file_size_bytes,
        display_name,
        bundle_id,
        version,
        build_number,
        minimum_os_version,
        executable,
        architectures,
        frameworks: frameworks_set.into_iter().collect(),
        plugins: plugins_set.into_iter().collect(),
        app_extensions_count,
        has_watch_app,
        estimated_app_ids_needed,
        file_sharing_enabled,
        special_app,
        icon_b64,
        error: None,
    }
}

// MARK: - On-Device Pure-Rust IPA Patcher & App Cloner

pub fn patch_ipa(req: &PatchIpaRequest) -> PatchIpaResult {
    let fail = |msg: String| PatchIpaResult {
        ok: false,
        output_path: req.output_path.clone(),
        applied_patches: Vec::new(),
        output_size_bytes: 0,
        error: Some(msg),
    };

    let src_path = Path::new(&req.source_path);
    let dst_path = Path::new(&req.output_path);

    let src_canon = std::fs::canonicalize(src_path).ok();
    let dst_canon = std::fs::canonicalize(dst_path).ok();
    if req.source_path == req.output_path
        || (src_canon.is_some() && src_canon == dst_canon)
    {
        return fail("Output path must be different from source IPA path".to_string());
    }

    let src_file = match File::open(src_path) {
        Ok(f) => f,
        Err(e) => return fail(format!("Cannot open source IPA: {e}")),
    };
    let mut archive = match ZipArchive::new(src_file) {
        Ok(a) => a,
        Err(e) => return fail(format!("Invalid source IPA archive: {e}")),
    };

    let mut names = Vec::with_capacity(archive.len());
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            names.push(entry.name().to_string());
        }
    }

    let Some(app_prefix) = find_app_prefix(&names) else {
        return fail("Source IPA has no Payload/*.app bundle".to_string());
    };

    if let Some(parent) = dst_path.parent().filter(|p| !p.as_os_str().is_empty()) {
        if let Err(e) = std::fs::create_dir_all(parent) {
            return fail(format!("Cannot create output directory: {e}"));
        }
    }

    // Write into an atomic sibling temp file so partial writes or symlink aliasing
    // never truncate or corrupt an existing IPA on iOS (/var <-> /private/var).
    let tmp_path = dst_path.with_file_name(format!(
        ".sf_patch_{}.tmp",
        uuid::Uuid::new_v4().simple()
    ));
    struct TmpCleanup(std::path::PathBuf, bool);
    impl Drop for TmpCleanup {
        fn drop(&mut self) {
            if !self.1 {
                let _ = std::fs::remove_file(&self.0);
            }
        }
    }
    let mut tmp_guard = TmpCleanup(tmp_path.clone(), false);

    let out_file = match File::create(&tmp_path) {
        Ok(f) => f,
        Err(e) => return fail(format!("Cannot create temporary output IPA: {e}")),
    };
    let mut writer = ZipWriter::new(out_file);
    let mut applied = Vec::new();

    let info_target = format!("{app_prefix}Info.plist");
    let plugins_prefix = format!("{app_prefix}PlugIns/");
    let watch_prefix = format!("{app_prefix}Watch/");
    let mut stripped_plugins_logged = false;
    let mut stripped_watch_logged = false;

    // Pre-load any requested `.dylib` / `.deb` tweak payloads before streaming the ZIP
    // Deduplicate by destination ZIP path so multiple tweaks never create duplicate archive entries.
    let mut injected_files_map: BTreeMap<String, crate::macho_injector::DebExtractedFile> =
        BTreeMap::new();
    let mut overwritten_zip_paths: BTreeSet<String> = BTreeSet::new();
    let mut lc_install_names: Vec<String> = Vec::new();
    for raw_tweak in &req.inject_tweak_paths {
        let trimmed = raw_tweak.trim();
        if trimmed.is_empty() {
            continue;
        }
        match crate::macho_injector::load_tweak_file(Path::new(trimmed)) {
            Ok(items) => {
                for item in items {
                    let full_zip = format!("{app_prefix}{}", item.app_rel_path);
                    overwritten_zip_paths.insert(full_zip.clone());
                    if let Some(ref lc) = item.lc_install_name {
                        if !lc_install_names.contains(lc) {
                            lc_install_names.push(lc.clone());
                        }
                    }
                    injected_files_map.insert(full_zip, item);
                }
            }
            Err(e) => return fail(e),
        }
    }

    // Pre-read original main CFBundleIdentifier & CFBundleExecutable from Info.plist
    let target_bundle_id = req
        .bundle_id
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let (original_bundle_id, main_exec_zip_path): (Option<String>, Option<String>) =
        if target_bundle_id.is_some() || !lc_install_names.is_empty() {
            archive
                .by_name(&info_target)
                .ok()
                .and_then(|mut e| {
                    let raw = read_limited(&mut e, MAX_PLIST_BYTES).ok()?;
                    let val = Value::from_reader(Cursor::new(&raw)).ok()?;
                    let dict = val.as_dictionary()?;
                    let bid = dict
                        .get("CFBundleIdentifier")
                        .and_then(|v| v.as_string())
                        .map(str::to_string);
                    let exe = dict
                        .get("CFBundleExecutable")
                        .and_then(|v| v.as_string())
                        .map(|s| format!("{app_prefix}{s}"));
                    Some((bid, exe))
                })
                .unwrap_or((None, None))
        } else {
            (None, None)
        };
    let mut exec_was_patched = false;

    for i in 0..archive.len() {
        let mut entry = match archive.by_index(i) {
            Ok(e) => e,
            Err(e) => return fail(format!("Zip entry read error: {e}")),
        };
        let name = entry.name().to_string();

        // Skip macOS AppleDouble junk, stale signatures, and any files being replaced by injected tweaks
        if name.starts_with("__MACOSX/")
            || name.contains("/_CodeSignature/")
            || name.ends_with("/_CodeSignature")
            || overwritten_zip_paths.contains(&name)
        {
            continue;
        }
        if req.strip_plugins && (name.starts_with(&plugins_prefix) || name == plugins_prefix.trim_end_matches('/')) {
            if !stripped_plugins_logged {
                applied.push("Stripped PlugIns/ extensions".to_string());
                stripped_plugins_logged = true;
            }
            continue;
        }
        if req.strip_watch && (name.starts_with(&watch_prefix) || name == watch_prefix.trim_end_matches('/')) {
            if !stripped_watch_logged {
                applied.push("Stripped Watch/ companion app".to_string());
                stripped_watch_logged = true;
            }
            continue;
        }

        let unix_mode = entry.unix_mode().unwrap_or(if entry.is_dir() { 0o755 } else { 0o644 });
        let options = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Deflated)
            .unix_permissions(unix_mode);

        if entry.is_dir() {
            let _ = writer.add_directory(&name, options);
            continue;
        }

        if name == info_target {
            let raw = match read_limited(&mut entry, MAX_PLIST_BYTES) {
                Ok(b) => b,
                Err(e) => return fail(format!("Failed reading Info.plist: {e}")),
            };
            let is_binary = raw.starts_with(b"bplist00");
            let mut val = match Value::from_reader(Cursor::new(&raw)) {
                Ok(v) => v,
                Err(e) => return fail(format!("Invalid Info.plist: {e}")),
            };
            if let Some(dict) = val.as_dictionary_mut() {
                if let Some(ref dn) = req.display_name {
                    let clean = dn.trim();
                    if !clean.is_empty() {
                        dict.insert("CFBundleDisplayName".to_string(), Value::String(clean.to_string()));
                        dict.insert("CFBundleName".to_string(), Value::String(clean.to_string()));
                        applied.push(format!("Renamed app -> {clean}"));
                    }
                }
                if let Some(ref bid) = req.bundle_id {
                    let clean = bid.trim();
                    if !clean.is_empty() {
                        dict.insert("CFBundleIdentifier".to_string(), Value::String(clean.to_string()));
                        applied.push(format!("Cloned Bundle ID -> {clean}"));
                    }
                }
                if let Some(ref ver) = req.version {
                    let clean = ver.trim();
                    if !clean.is_empty() {
                        dict.insert("CFBundleShortVersionString".to_string(), Value::String(clean.to_string()));
                        applied.push(format!("Set version -> {clean}"));
                    }
                }
                if let Some(ref min_os) = req.minimum_os_version {
                    let clean = min_os.trim();
                    if !clean.is_empty() {
                        dict.insert("MinimumOSVersion".to_string(), Value::String(clean.to_string()));
                        applied.push(format!("Set MinimumOSVersion -> {clean}"));
                    }
                }
                if req.enable_file_sharing {
                    dict.insert("UIFileSharingEnabled".to_string(), Value::Boolean(true));
                    dict.insert("LSSupportsOpeningDocumentsInPlace".to_string(), Value::Boolean(true));
                    applied.push("Enabled Files app document sharing".to_string());
                }
                if req.remove_supported_devices && dict.remove("UISupportedDevices").is_some() {
                    applied.push("Removed UISupportedDevices restriction".to_string());
                }
            }

            let mut out_plist = Vec::new();
            let write_res = if is_binary {
                val.to_writer_binary(&mut out_plist)
            } else {
                val.to_writer_xml(&mut out_plist)
            };
            if let Err(e) = write_res {
                return fail(format!("Failed serializing patched Info.plist: {e}"));
            }
            if let Err(e) = writer.start_file(&name, options) {
                return fail(format!("Failed writing patched Info.plist: {e}"));
            }
            if let Err(e) = writer.write_all(&out_plist) {
                return fail(format!("Failed writing patched Info.plist bytes: {e}"));
            }
        } else if name.starts_with(&plugins_prefix)
            && name.ends_with(".appex/Info.plist")
            && target_bundle_id.is_some()
        {
            let raw = match read_limited(&mut entry, MAX_PLIST_BYTES) {
                Ok(b) => b,
                Err(e) => return fail(format!("Failed reading extension Info.plist '{name}': {e}")),
            };
            let is_binary = raw.starts_with(b"bplist00");
            let new_bid = target_bundle_id.as_deref().unwrap_or("");
            let orig_bid = original_bundle_id.as_deref().unwrap_or("");
            let mut final_bytes = raw.clone();

            if !new_bid.is_empty() && !orig_bid.is_empty() && !new_bid.eq_ignore_ascii_case(orig_bid) {
                if let Ok(mut val) = Value::from_reader(Cursor::new(&raw)) {
                    if let Some(dict) = val.as_dictionary_mut() {
                        if let Some(ext_bid) = dict
                            .get("CFBundleIdentifier")
                            .and_then(|v| v.as_string())
                            .map(str::to_string)
                        {
                            let prefix = format!("{orig_bid}.");
                            let updated = if ext_bid.starts_with(&prefix) {
                                format!("{new_bid}.{}", &ext_bid[prefix.len()..])
                            } else if let Some(last_seg) = ext_bid.rsplit('.').next() {
                                format!("{new_bid}.{last_seg}")
                            } else {
                                ext_bid.clone()
                            };
                            if updated != ext_bid {
                                dict.insert("CFBundleIdentifier".to_string(), Value::String(updated));
                                let mut out_plist = Vec::new();
                                let ok_ser = if is_binary {
                                    val.to_writer_binary(&mut out_plist).is_ok()
                                } else {
                                    val.to_writer_xml(&mut out_plist).is_ok()
                                };
                                if ok_ser {
                                    final_bytes = out_plist;
                                }
                            }
                        }
                    }
                }
            }

            if let Err(e) = writer.start_file(&name, options) {
                return fail(format!("Failed writing extension Info.plist '{name}': {e}"));
            }
            if let Err(e) = writer.write_all(&final_bytes) {
                return fail(format!("Failed writing extension Info.plist bytes '{name}': {e}"));
            }
        } else if !lc_install_names.is_empty()
            && main_exec_zip_path.as_deref() == Some(name.as_str())
        {
            const MAX_EXEC_BYTES: usize = 512 * 1024 * 1024;
            let mut exec_bytes = match read_limited(&mut entry, MAX_EXEC_BYTES) {
                Ok(b) => b,
                Err(e) => return fail(format!("Failed reading main Mach-O executable '{name}': {e}")),
            };
            for lc in &lc_install_names {
                match crate::macho_injector::inject_load_dylib_bytes(&mut exec_bytes, lc, false) {
                    Ok(true) => applied.push(format!("Injected LC_LOAD_DYLIB -> {lc}")),
                    Ok(false) => applied.push(format!("LC_LOAD_DYLIB already present -> {lc}")),
                    Err(e) => return fail(format!("Mach-O tweak injection failed: {e}")),
                }
            }
            exec_was_patched = true;
            if let Err(e) = writer.start_file(&name, options) {
                return fail(format!("Failed writing patched executable '{name}': {e}"));
            }
            if let Err(e) = writer.write_all(&exec_bytes) {
                return fail(format!("Failed writing patched executable bytes: {e}"));
            }
        } else {
            // Preserve original compressed payload, Unix permissions, and symlink mode bits verbatim
            // (20x faster on large IPAs and never corrupts framework symlinks).
            if let Err(e) = writer.raw_copy_file(entry) {
                return fail(format!("Zip raw_copy_file failed on '{name}': {e}"));
            }
        }
    }

    if !lc_install_names.is_empty() && !exec_was_patched {
        return fail("Main app Mach-O executable was not found in IPA for tweak injection".to_string());
    }

    for (full_zip, item) in injected_files_map {
        let is_macho = item.bytes.len() >= 4
            && matches!(
                u32::from_le_bytes([item.bytes[0], item.bytes[1], item.bytes[2], item.bytes[3]]),
                0xFEED_FACF | 0xFEED_FACE | 0xBEBA_FECA | 0xBFBA_FECA
            );
        let perms = if item.lc_install_name.is_some() || is_macho {
            0o755
        } else {
            0o644
        };
        let opts = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Deflated)
            .unix_permissions(perms);
        if let Err(e) = writer.start_file(&full_zip, opts) {
            return fail(format!("Failed adding injected tweak '{full_zip}': {e}"));
        }
        if let Err(e) = writer.write_all(&item.bytes) {
            return fail(format!("Failed writing injected tweak '{full_zip}': {e}"));
        }
    }

    if let Err(e) = writer.finish() {
        return fail(format!("Failed finalizing patched IPA: {e}"));
    }

    if let Err(e) = std::fs::rename(&tmp_path, dst_path) {
        return fail(format!("Failed committing patched IPA: {e}"));
    }
    tmp_guard.1 = true;

    let output_size_bytes = std::fs::metadata(dst_path).map(|m| m.len()).unwrap_or(0);
    PatchIpaResult {
        ok: true,
        output_path: req.output_path.clone(),
        applied_patches: applied,
        output_size_bytes,
        error: None,
    }
}

// MARK: - Live Anisette v3 Mirror Prober

pub async fn probe_anisette_servers(urls: Vec<String>) -> Vec<AnisetteProbeResult> {
    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(6))
        .user_agent(concat!("SignForgeMobile/", env!("CARGO_PKG_VERSION")))
        .build()
    {
        Ok(c) => c,
        Err(e) => {
            return urls
                .into_iter()
                .take(12)
                .map(|url| AnisetteProbeResult {
                    url,
                    online: false,
                    latency_ms: 0,
                    status_code: None,
                    detail: format!("HTTP client error: {e}"),
                })
                .collect();
        }
    };

    let mut handles = Vec::new();
    for raw_url in urls.into_iter().take(12) {
        let clean = raw_url.trim().trim_end_matches('/').to_string();
        if clean.is_empty()
            || (!clean.starts_with("https://") && !clean.starts_with("http://"))
        {
            continue;
        }
        let c = client.clone();
        handles.push(tokio::spawn(async move {
            let started = Instant::now();
            let probe_url = format!("{clean}/v3/client_info");
            match c.get(&probe_url).send().await {
                Ok(resp) => {
                    let ms = started.elapsed().as_millis() as u64;
                    let code = resp.status().as_u16();
                    let ok = (200..400).contains(&code);
                    AnisetteProbeResult {
                        url: clean,
                        online: ok,
                        latency_ms: ms,
                        status_code: Some(code),
                        detail: if ok { format!("HTTP {code} · {ms} ms") } else { format!("HTTP {code}") },
                    }
                }
                Err(e) => AnisetteProbeResult {
                    url: clean,
                    online: false,
                    latency_ms: started.elapsed().as_millis() as u64,
                    status_code: None,
                    detail: e.to_string(),
                },
            }
        }));
    }

    let mut results = Vec::new();
    for h in handles {
        if let Ok(r) = h.await {
            results.push(r);
        }
    }
    results.sort_by(|a, b| b.online.cmp(&a.online).then_with(|| a.latency_ms.cmp(&b.latency_ms)));
    results
}
