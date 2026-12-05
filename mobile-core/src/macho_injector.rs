// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

//! Pure-Rust Mach-O ARM64/Fat LC_LOAD_DYLIB injector and Debian `.deb` (`data.tar.gz` / `data.tar`)
//! unpacker for on-device iOS Zero-PC tweak injection inside `signforge-core`.

use flate2::read::GzDecoder;
use std::io::{Read, Write};
use std::path::Path;

const MH_MAGIC_64: u32 = 0xFEED_FACF;
const FAT_MAGIC: u32 = 0xCAFE_BABE;
const FAT_MAGIC_64: u32 = 0xCAFE_BABF;

const LC_SEGMENT_64: u32 = 0x19;
const LC_LOAD_DYLIB: u32 = 0x0000_000C;
const LC_LOAD_WEAK_DYLIB: u32 = 0x8000_0018;
const LC_ID_DYLIB: u32 = 0x0000_000D;

const AR_MAGIC: &[u8] = b"!<arch>\n";
const MAX_DEB_ENTRY_BYTES: usize = 96 * 1024 * 1024;
const MAX_DEB_TAR_BYTES: usize = MAX_DEB_ENTRY_BYTES * 2;
const MAX_LZMA_MEMLIMIT: usize = 64 * 1024 * 1024;

struct LimitedWriter {
    buf: Vec<u8>,
    max: usize,
}

impl LimitedWriter {
    fn new(max: usize) -> Self {
        Self {
            buf: Vec::new(),
            max,
        }
    }
}

impl Write for LimitedWriter {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        if self.buf.len().saturating_add(data.len()) > self.max {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "Decompressed archive exceeds safety limit",
            ));
        }
        self.buf.extend_from_slice(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct DebExtractedFile {
    /// Target relative path inside `.app` (e.g. `Frameworks/MyTweak.dylib` or `MyBundle.bundle/info.plist`)
    pub app_rel_path: String,
    pub bytes: Vec<u8>,
    /// If Some(install_name), patch the main Mach-O executable with LC_LOAD_DYLIB(install_name)
    pub lc_install_name: Option<String>,
}

fn align8(n: usize) -> usize {
    (n + 7) & !7
}

fn read_u32_le(buf: &[u8], off: usize) -> Result<u32, String> {
    let slice = buf
        .get(off..off + 4)
        .ok_or_else(|| "Unexpected EOF reading u32 LE".to_string())?;
    Ok(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn read_u32_be(buf: &[u8], off: usize) -> Result<u32, String> {
    let slice = buf
        .get(off..off + 4)
        .ok_or_else(|| "Unexpected EOF reading u32 BE".to_string())?;
    Ok(u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn read_u64_le(buf: &[u8], off: usize) -> Result<u64, String> {
    let slice = buf
        .get(off..off + 8)
        .ok_or_else(|| "Unexpected EOF reading u64 LE".to_string())?;
    Ok(u64::from_le_bytes([
        slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6], slice[7],
    ]))
}

fn read_u64_be(buf: &[u8], off: usize) -> Result<u64, String> {
    let slice = buf
        .get(off..off + 8)
        .ok_or_else(|| "Unexpected EOF reading u64 BE".to_string())?;
    Ok(u64::from_be_bytes([
        slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6], slice[7],
    ]))
}

fn write_u32_le(buf: &mut [u8], off: usize, val: u32) {
    buf[off..off + 4].copy_from_slice(&val.to_le_bytes());
}

fn parse_slice_64(
    buf: &[u8],
    slice_offset: usize,
    slice_size: usize,
) -> Result<(u32, u32, usize, Vec<String>), String> {
    let slice_end = slice_offset
        .checked_add(slice_size)
        .ok_or_else(|| "Mach-O slice offset overflow".to_string())?;
    if slice_size < 32 || slice_end > buf.len() {
        return Err("Mach-O 64-bit slice truncated".to_string());
    }
    let magic = read_u32_le(buf, slice_offset)?;
    if magic != MH_MAGIC_64 {
        return Err(format!("Unsupported Mach-O magic 0x{magic:08x}"));
    }
    let ncmds = read_u32_le(buf, slice_offset + 16)?;
    let sizeofcmds = read_u32_le(buf, slice_offset + 20)?;

    let mut cursor = slice_offset
        .checked_add(32)
        .ok_or_else(|| "Mach-O cursor overflow".to_string())?;
    let cmd_end = cursor
        .checked_add(sizeofcmds as usize)
        .ok_or_else(|| "Mach-O sizeofcmds overflow".to_string())?;
    if cmd_end > slice_end {
        return Err("Mach-O sizeofcmds exceeds slice bounds".to_string());
    }

    let mut existing = Vec::new();
    let mut min_section_off = slice_size;

    for _ in 0..ncmds {
        if cursor.checked_add(8).is_none_or(|e| e > cmd_end) {
            return Err("Truncated Mach-O load command".to_string());
        }
        let cmd = read_u32_le(buf, cursor)?;
        let cmdsize = read_u32_le(buf, cursor + 4)? as usize;
        let next_cursor = cursor
            .checked_add(cmdsize)
            .ok_or_else(|| "Mach-O load command size overflow".to_string())?;
        if cmdsize < 8 || next_cursor > cmd_end {
            return Err(format!("Invalid Mach-O load command size {cmdsize}"));
        }

        if matches!(cmd, LC_LOAD_DYLIB | LC_LOAD_WEAK_DYLIB | LC_ID_DYLIB) && cmdsize >= 24 {
            let name_off = read_u32_le(buf, cursor + 8)? as usize;
            if name_off >= 24 && name_off < cmdsize {
                let raw = &buf[cursor + name_off..next_cursor];
                let end_idx = raw.iter().position(|&b| b == 0).unwrap_or(raw.len());
                existing.push(String::from_utf8_lossy(&raw[..end_idx]).to_string());
            }
        } else if cmd == LC_SEGMENT_64 && cmdsize >= 72 {
            let segname_raw = &buf[cursor + 8..cursor + 24];
            let seg_end = segname_raw.iter().position(|&b| b == 0).unwrap_or(16);
            let segname = &segname_raw[..seg_end];
            let fileoff = read_u64_le(buf, cursor + 40)? as usize;
            let filesize = read_u64_le(buf, cursor + 48)? as usize;
            let nsects = read_u32_le(buf, cursor + 64)? as usize;

            let mut sect_cursor = cursor + 72;
            for _ in 0..nsects {
                let Some(sect_end) = sect_cursor.checked_add(80) else {
                    break;
                };
                if sect_end > next_cursor {
                    break;
                }
                let sect_size = read_u64_le(buf, sect_cursor + 40)?;
                let sect_off = read_u32_le(buf, sect_cursor + 48)? as usize;
                if sect_size > 0 && sect_off > 0 && sect_off < min_section_off {
                    min_section_off = sect_off;
                }
                sect_cursor = sect_end;
            }
            if segname != b"__PAGEZERO"
                && segname != b"__TEXT"
                && filesize > 0
                && fileoff > 0
                && fileoff < min_section_off
            {
                min_section_off = fileoff;
            }
        }
        cursor = next_cursor;
    }

    Ok((ncmds, sizeofcmds, min_section_off, existing))
}

fn inject_slice_64(
    buf: &mut [u8],
    slice_offset: usize,
    slice_size: usize,
    install_name: &str,
    weak: bool,
) -> Result<bool, String> {
    let (ncmds, sizeofcmds, min_section_off, existing) =
        parse_slice_64(buf, slice_offset, slice_size)?;
    if existing.iter().any(|s| s == install_name) {
        return Ok(false);
    }

    let name_len_nul = install_name
        .len()
        .checked_add(1)
        .ok_or_else(|| "Install name too long".to_string())?;
    let cmdsize = align8(24usize.saturating_add(name_len_nul));
    let cmdsize_u32 = u32::try_from(cmdsize)
        .map_err(|_| "Install name exceeds u32 load command size".to_string())?;
    let new_ncmds = ncmds
        .checked_add(1)
        .ok_or_else(|| "Mach-O ncmds overflow".to_string())?;
    let new_sizeofcmds = sizeofcmds
        .checked_add(cmdsize_u32)
        .ok_or_else(|| "Mach-O sizeofcmds overflow".to_string())?;

    let insert_rel = 32usize
        .checked_add(sizeofcmds as usize)
        .ok_or_else(|| "Mach-O insert offset overflow".to_string())?;
    let insert_end_rel = insert_rel
        .checked_add(cmdsize)
        .ok_or_else(|| "Mach-O insert end overflow".to_string())?;
    if insert_end_rel > min_section_off {
        return Err(format!(
            "Not enough Mach-O header padding for {install_name} (need {cmdsize}B, have {}B)",
            min_section_off.saturating_sub(insert_rel)
        ));
    }

    let mut lc = vec![0u8; cmdsize];
    let cmd_code = if weak { LC_LOAD_WEAK_DYLIB } else { LC_LOAD_DYLIB };
    write_u32_le(&mut lc, 0, cmd_code);
    write_u32_le(&mut lc, 4, cmdsize_u32);
    write_u32_le(&mut lc, 8, 24);
    write_u32_le(&mut lc, 12, 2);
    write_u32_le(&mut lc, 16, 0x0001_0000);
    write_u32_le(&mut lc, 20, 0x0001_0000);
    lc[24..24 + install_name.len()].copy_from_slice(install_name.as_bytes());

    let abs_off = slice_offset
        .checked_add(insert_rel)
        .ok_or_else(|| "Mach-O absolute write offset overflow".to_string())?;
    let abs_end = abs_off
        .checked_add(cmdsize)
        .ok_or_else(|| "Mach-O absolute write end overflow".to_string())?;
    if abs_end > buf.len() {
        return Err("Mach-O load command write exceeds buffer bounds".to_string());
    }
    buf[abs_off..abs_end].copy_from_slice(&lc);
    write_u32_le(buf, slice_offset + 16, new_ncmds);
    write_u32_le(buf, slice_offset + 20, new_sizeofcmds);
    Ok(true)
}

fn fat_slices(buf: &[u8]) -> Result<Option<Vec<(usize, usize)>>, String> {
    if buf.len() < 8 {
        return Ok(None);
    }
    let magic_be = read_u32_be(buf, 0)?;
    if !matches!(magic_be, FAT_MAGIC | FAT_MAGIC_64) {
        return Ok(None);
    }
    let nfat = read_u32_be(buf, 4)? as usize;
    if nfat == 0 || nfat > 16 {
        return Err(format!("Invalid Fat Mach-O slice count: {nfat}"));
    }
    let is_64 = magic_be == FAT_MAGIC_64;
    let stride = if is_64 { 32 } else { 20 };
    let mut slices = Vec::with_capacity(nfat);
    for i in 0..nfat {
        let entry = 8 + i * stride;
        if entry + stride > buf.len() {
            return Err("Truncated Fat Mach-O header".to_string());
        }
        let (offset, size) = if is_64 {
            let off = usize::try_from(read_u64_be(buf, entry + 8)?)
                .map_err(|_| "Fat64 slice offset exceeds address space".to_string())?;
            let sz = usize::try_from(read_u64_be(buf, entry + 16)?)
                .map_err(|_| "Fat64 slice size exceeds address space".to_string())?;
            (off, sz)
        } else {
            (
                read_u32_be(buf, entry + 8)? as usize,
                read_u32_be(buf, entry + 12)? as usize,
            )
        };
        if offset.checked_add(size).is_none_or(|end| end > buf.len()) {
            return Err("Fat Mach-O slice exceeds file bounds".to_string());
        }
        slices.push((offset, size));
    }
    Ok(Some(slices))
}

/// Inject `LC_LOAD_DYLIB` into an in-memory 64-bit ARM64 or universal Fat Mach-O binary.
/// Returns `Ok(true)` if modified, `Ok(false)` if `install_name` was already present.
pub fn inject_load_dylib_bytes(
    buf: &mut [u8],
    install_name: &str,
    weak: bool,
) -> Result<bool, String> {
    if buf.len() < 32 {
        return Err("Binary too small to be a Mach-O executable".to_string());
    }
    let magic_le = read_u32_le(buf, 0)?;

    if magic_le == MH_MAGIC_64 {
        return inject_slice_64(buf, 0, buf.len(), install_name, weak);
    }
    if let Some(slices) = fat_slices(buf)? {
        let mut patched = false;
        let mut slices_64 = 0usize;
        for (offset, size) in slices {
            if size >= 32 && read_u32_le(buf, offset)? == MH_MAGIC_64 {
                slices_64 += 1;
                if inject_slice_64(buf, offset, size, install_name, weak)? {
                    patched = true;
                }
            }
        }
        if slices_64 == 0 {
            return Err("Fat Mach-O contains no 64-bit slice".to_string());
        }
        return Ok(patched);
    }

    Err("Unrecognized Mach-O header magic".to_string())
}

/// Safely rewrite legacy jailbreak CydiaSubstrate / libsubstrate paths in an injected Mach-O in-place.
pub fn remap_legacy_substrate_refs_bytes(buf: &mut [u8]) -> usize {
    const LEGACY_MAP: &[(&[u8], &[u8])] = &[
        (
            b"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            b"@rpath/CydiaSubstrate.framework/CydiaSubstrate",
        ),
        (
            b"/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            b"@rpath/CydiaSubstrate.framework/CydiaSubstrate",
        ),
        (b"/usr/lib/libsubstrate.dylib", b"@rpath/libsubstrate.dylib"),
        (
            b"/var/jb/usr/lib/libsubstrate.dylib",
            b"@rpath/libsubstrate.dylib",
        ),
    ];

    fn patch_slice(buf: &mut [u8], off: usize, sz: usize) -> usize {
        let Some(slice_end) = off.checked_add(sz) else {
            return 0;
        };
        if sz < 32 || slice_end > buf.len() {
            return 0;
        }
        let Ok(magic) = read_u32_le(buf, off) else {
            return 0;
        };
        if magic != MH_MAGIC_64 {
            return 0;
        }
        let ncmds = read_u32_le(buf, off + 16).unwrap_or(0);
        let sizeofcmds = read_u32_le(buf, off + 20).unwrap_or(0) as usize;
        let mut cur = off + 32;
        let end = cur.saturating_add(sizeofcmds).min(slice_end);
        let mut count = 0usize;
        for _ in 0..ncmds {
            if cur.saturating_add(8) > end {
                break;
            }
            let cmd = read_u32_le(buf, cur).unwrap_or(0);
            let cmdsize = read_u32_le(buf, cur + 4).unwrap_or(0) as usize;
            let Some(next_cur) = cur.checked_add(cmdsize) else {
                break;
            };
            if cmdsize < 8 || next_cur > end {
                break;
            }
            if matches!(cmd, LC_LOAD_DYLIB | LC_LOAD_WEAK_DYLIB) && cmdsize >= 24 {
                let name_off = read_u32_le(buf, cur + 8).unwrap_or(0) as usize;
                if name_off >= 24 && name_off < cmdsize {
                    let slot = &mut buf[cur + name_off..next_cur];
                    let nul = slot.iter().position(|&b| b == 0).unwrap_or(slot.len());
                    if let Some(&(_, target)) =
                        LEGACY_MAP.iter().find(|&&(legacy, _)| legacy == &slot[..nul])
                    {
                        if target.len() + 1 <= slot.len() {
                            slot.fill(0);
                            slot[..target.len()].copy_from_slice(target);
                            count += 1;
                        }
                    }
                }
            }
            cur = next_cur;
        }
        count
    }

    if buf.len() < 32 {
        return 0;
    }
    if read_u32_le(buf, 0).ok() == Some(MH_MAGIC_64) {
        return patch_slice(buf, 0, buf.len());
    }
    if let Ok(Some(slices)) = fat_slices(buf) {
        let mut total = 0usize;
        for (off, sz) in slices {
            total += patch_slice(buf, off, sz);
        }
        return total;
    }
    0
}

fn parse_tar_octal(field: &[u8]) -> Result<usize, String> {
    let s = String::from_utf8_lossy(field);
    let trimmed = s.trim_matches(|c: char| c == '\0' || c.is_ascii_whitespace());
    if trimmed.is_empty() {
        return Ok(0);
    }
    usize::from_str_radix(trimmed, 8).map_err(|_| format!("Malformed tar octal size: '{trimmed}'"))
}

/// Extract `.dylib`, `.framework/*`, and `.bundle/*` entries from a `.deb` archive (`data.tar.gz` or `data.tar`).
pub fn extract_deb_tweak_files(deb_bytes: &[u8], source_name: &str) -> Result<Vec<DebExtractedFile>, String> {
    if !deb_bytes.starts_with(AR_MAGIC) {
        return Err(format!("{source_name} is not a valid Debian .deb archive"));
    }
    let mut pos = AR_MAGIC.len();
    let mut data_tar: Option<(String, &[u8])> = None;

    while pos + 60 <= deb_bytes.len() {
        let hdr = &deb_bytes[pos..pos + 60];
        pos += 60;
        let name = String::from_utf8_lossy(&hdr[0..16])
            .trim()
            .trim_end_matches('/')
            .to_string();
        let size: usize = String::from_utf8_lossy(&hdr[48..58])
            .trim()
            .parse()
            .map_err(|_| format!("Corrupted .deb member header in {source_name}"))?;
        if pos + size > deb_bytes.len() {
            return Err(format!("Truncated .deb member '{name}' in {source_name}"));
        }
        let body = &deb_bytes[pos..pos + size];
        pos += size;
        if pos % 2 == 1 {
            pos += 1;
        }
        if name.starts_with("data.tar") {
            data_tar = Some((name, body));
            break;
        }
    }

    let (tar_name, tar_raw) =
        data_tar.ok_or_else(|| format!("No data.tar.* payload inside {source_name}"))?;

    let tar_bytes: Vec<u8> = if tar_name == "data.tar" {
        if tar_raw.len() > MAX_DEB_TAR_BYTES {
            return Err(format!("Uncompressed {tar_name} exceeds safety limit"));
        }
        tar_raw.to_vec()
    } else if tar_name.ends_with(".gz") {
        let dec = GzDecoder::new(tar_raw);
        let mut out = Vec::new();
        dec.take((MAX_DEB_TAR_BYTES as u64).saturating_add(1))
            .read_to_end(&mut out)
            .map_err(|e| format!("Failed decompressing {tar_name}: {e}"))?;
        if out.len() > MAX_DEB_TAR_BYTES {
            return Err(format!("Decompressed {tar_name} exceeds safety limit"));
        }
        out
    } else if tar_name.ends_with(".xz") {
        let mut cursor = std::io::Cursor::new(tar_raw);
        let mut out = LimitedWriter::new(MAX_DEB_TAR_BYTES);
        lzma_rs::xz_decompress(&mut cursor, &mut out)
            .map_err(|e| format!("Failed decompressing XZ {tar_name}: {e}"))?;
        out.buf
    } else if tar_name.ends_with(".lzma") {
        let mut cursor = std::io::Cursor::new(tar_raw);
        let mut out = LimitedWriter::new(MAX_DEB_TAR_BYTES);
        let opts = lzma_rs::decompress::Options {
            memlimit: Some(MAX_LZMA_MEMLIMIT),
            ..Default::default()
        };
        lzma_rs::lzma_decompress_with_options(&mut cursor, &mut out, &opts)
            .map_err(|e| format!("Failed decompressing LZMA {tar_name}: {e}"))?;
        out.buf
    } else if tar_name.ends_with(".zst") {
        let dec = ruzstd::decoding::StreamingDecoder::new(std::io::Cursor::new(tar_raw))
            .map_err(|e| format!("Failed initializing Zstd decoder for {tar_name}: {e}"))?;
        let mut out = Vec::new();
        dec.take((MAX_DEB_TAR_BYTES as u64).saturating_add(1))
            .read_to_end(&mut out)
            .map_err(|e| format!("Failed decompressing Zstd {tar_name}: {e}"))?;
        if out.len() > MAX_DEB_TAR_BYTES {
            return Err(format!("Decompressed {tar_name} exceeds safety limit"));
        }
        out
    } else {
        return Err(format!(
            "{source_name} uses unsupported compression '{tar_name}' (supported: .gz, .xz, .lzma, .zst, .tar)"
        ));
    };

    // Parse standard POSIX/USTAR tar blocks (512-byte headers)
    let mut out_files: Vec<DebExtractedFile> = Vec::new();
    let mut cursor = 0usize;
    let mut long_name_override: Option<String> = None;

    while cursor + 512 <= tar_bytes.len() {
        let hdr = &tar_bytes[cursor..cursor + 512];
        cursor += 512;
        if hdr.iter().all(|&b| b == 0) {
            break;
        }
        let typeflag = hdr[156];
        let size = parse_tar_octal(&hdr[124..136])?;
        let entry_end = cursor
            .checked_add(size)
            .ok_or_else(|| format!("Tar entry size overflow in {source_name}"))?;
        if size > MAX_DEB_ENTRY_BYTES || entry_end > tar_bytes.len() {
            return Err(format!("Invalid or oversized tar entry in {source_name}"));
        }
        let entry_bytes = &tar_bytes[cursor..entry_end];
        let blocks = size.div_ceil(512);
        cursor = cursor
            .checked_add(blocks.saturating_mul(512))
            .ok_or_else(|| format!("Tar block cursor overflow in {source_name}"))?;

        // GNU LongLink ('L')
        if typeflag == b'L' {
            let end = entry_bytes.iter().position(|&b| b == 0).unwrap_or(entry_bytes.len());
            long_name_override = Some(String::from_utf8_lossy(&entry_bytes[..end]).to_string());
            continue;
        }

        let raw_name = if let Some(ov) = long_name_override.take() {
            ov
        } else {
            let name_part = &hdr[0..100];
            let name_end = name_part.iter().position(|&b| b == 0).unwrap_or(100);
            let prefix_part = &hdr[345..500];
            let prefix_end = prefix_part.iter().position(|&b| b == 0).unwrap_or(155);
            let pfx = String::from_utf8_lossy(&prefix_part[..prefix_end]);
            let nm = String::from_utf8_lossy(&name_part[..name_end]);
            if pfx.is_empty() {
                nm.to_string()
            } else {
                format!("{pfx}/{nm}")
            }
        };

        // Regular file only ('0' or '\0')
        if typeflag != b'0' && typeflag != 0 {
            continue;
        }
        let normalized = raw_name.replace('\\', "/");
        let cleaned = normalized.trim_start_matches("./").trim_start_matches('/');
        if cleaned.split('/').any(|seg| seg == ".." || seg.contains(':')) {
            return Err(format!("Path traversal rejected in {source_name}: {cleaned}"));
        }

        let segments: Vec<&str> = cleaned.split('/').filter(|s| !s.is_empty()).collect();
        if let Some(fw_idx) = segments.iter().position(|s| s.to_ascii_lowercase().ends_with(".framework")) {
            let fw_name = segments[fw_idx];
            let fw_stem = &fw_name[..fw_name.len() - ".framework".len()];
            let rel_inside = segments[fw_idx..].join("/");
            let is_main_bin = segments.len() == fw_idx + 2 && segments[fw_idx + 1] == fw_stem;
            let mut payload = entry_bytes.to_vec();
            let lc = if is_main_bin {
                remap_legacy_substrate_refs_bytes(&mut payload);
                Some(format!("@executable_path/Frameworks/{fw_name}/{fw_stem}"))
            } else {
                None
            };
            out_files.push(DebExtractedFile {
                app_rel_path: format!("Frameworks/{rel_inside}"),
                bytes: payload,
                lc_install_name: lc,
            });
        } else if let Some(b_idx) = segments.iter().position(|s| s.to_ascii_lowercase().ends_with(".bundle")) {
            let rel_inside = segments[b_idx..].join("/");
            out_files.push(DebExtractedFile {
                app_rel_path: rel_inside,
                bytes: entry_bytes.to_vec(),
                lc_install_name: None,
            });
        } else if let Some(fname) = segments.last() {
            if fname.to_ascii_lowercase().ends_with(".dylib") {
                let mut payload = entry_bytes.to_vec();
                remap_legacy_substrate_refs_bytes(&mut payload);
                out_files.push(DebExtractedFile {
                    app_rel_path: format!("Frameworks/{fname}"),
                    bytes: payload,
                    lc_install_name: Some(format!("@executable_path/Frameworks/{fname}")),
                });
            }
        }
    }

    if out_files.is_empty() {
        return Err(format!("No .dylib, .framework, or .bundle payloads found inside {source_name}"));
    }
    Ok(out_files)
}

/// Load a `.dylib` or `.deb` file from disk into ready-to-embed `DebExtractedFile` entries.
pub fn load_tweak_file(path: &Path) -> Result<Vec<DebExtractedFile>, String> {
    let fname = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| "Invalid tweak filename".to_string())?;
    let low = fname.to_ascii_lowercase();
    let meta = std::fs::metadata(path).map_err(|e| format!("Cannot stat tweak {fname}: {e}"))?;
    if meta.len() > MAX_DEB_TAR_BYTES as u64 {
        return Err(format!(
            "Tweak file '{fname}' exceeds maximum safety size ({} MB)",
            MAX_DEB_TAR_BYTES / (1024 * 1024)
        ));
    }
    let mut raw = std::fs::read(path).map_err(|e| format!("Cannot read tweak {fname}: {e}"))?;

    if low.ends_with(".dylib") {
        remap_legacy_substrate_refs_bytes(&mut raw);
        Ok(vec![DebExtractedFile {
            app_rel_path: format!("Frameworks/{fname}"),
            bytes: raw,
            lc_install_name: Some(format!("@executable_path/Frameworks/{fname}")),
        }])
    } else if low.ends_with(".deb") {
        extract_deb_tweak_files(&raw, fname)
    } else {
        Err(format!("Unsupported tweak file '{fname}' (expected .dylib or .deb)"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::Compression;
    use flate2::write::GzEncoder;
    use std::io::Write;

    fn make_synthetic_macho64() -> Vec<u8> {
        let mut buf = vec![0u8; 4096];
        // mach_header_64: magic, cputype(ARM64), subtype, filetype(EXECUTE), ncmds(1), sizeofcmds(152), flags, reserved
        write_u32_le(&mut buf, 0, MH_MAGIC_64);
        write_u32_le(&mut buf, 4, 0x0100_000C);
        write_u32_le(&mut buf, 12, 2);
        write_u32_le(&mut buf, 16, 1); // ncmds = 1
        write_u32_le(&mut buf, 20, 152); // LC_SEGMENT_64 (72) + 1 section_64 (80)

        // LC_SEGMENT_64 (__TEXT) with 1 section at file offset 2048
        let lc = 32;
        write_u32_le(&mut buf, lc, LC_SEGMENT_64);
        write_u32_le(&mut buf, lc + 4, 152);
        buf[lc + 8..lc + 14].copy_from_slice(b"__TEXT");
        buf[lc + 40..lc + 48].copy_from_slice(&0u64.to_le_bytes()); // fileoff
        buf[lc + 48..lc + 56].copy_from_slice(&4096u64.to_le_bytes()); // filesize
        write_u32_le(&mut buf, lc + 64, 1); // nsects = 1

        // section_64 (__text) starting at offset 2048, size 256
        let s = lc + 72;
        buf[s..s + 6].copy_from_slice(b"__text");
        buf[s + 40..s + 48].copy_from_slice(&256u64.to_le_bytes());
        write_u32_le(&mut buf, s + 48, 2048);
        buf
    }

    #[test]
    fn injects_lc_load_dylib_idempotently() {
        let mut bin = make_synthetic_macho64();
        let target = "@executable_path/Frameworks/OpenTweak.dylib";
        assert_eq!(inject_load_dylib_bytes(&mut bin, target, false).unwrap(), true);
        // Second call must be idempotent
        assert_eq!(inject_load_dylib_bytes(&mut bin, target, false).unwrap(), false);
        let (ncmds, _, _, dylibs) = parse_slice_64(&bin, 0, bin.len()).unwrap();
        assert_eq!(ncmds, 2);
        assert!(dylibs.iter().any(|d| d == target));
    }

    #[test]
    fn unpacks_deb_with_gzip_tar_and_remaps_substrate() {
        // Build a synthetic dylib referencing CydiaSubstrate
        let mut dylib = make_synthetic_macho64();
        inject_load_dylib_bytes(
            &mut dylib,
            "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
            false,
        )
        .unwrap();

        // Build a minimal USTAR tar block
        let mut tar = vec![0u8; 512];
        let path = b"./Library/MobileSubstrate/DynamicLibraries/DemoTweak.dylib";
        tar[..path.len()].copy_from_slice(path);
        tar[100..107].copy_from_slice(b"0000644");
        let size_oct = format!("{:011o}", dylib.len());
        tar[124..135].copy_from_slice(size_oct.as_bytes());
        tar[156] = b'0';
        tar[257..263].copy_from_slice(b"ustar\0");
        tar.extend_from_slice(&dylib);
        let pad = (512 - (dylib.len() % 512)) % 512;
        tar.extend(std::iter::repeat_n(0u8, pad + 1024));

        let mut gz = GzEncoder::new(Vec::new(), Compression::default());
        gz.write_all(&tar).unwrap();
        let tar_gz = gz.finish().unwrap();

        // Build Debian `ar` container
        let mut deb = Vec::from(AR_MAGIC);
        let ar_hdr = format!("{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n", "data.tar.gz", "0", "0", "0", "100644", tar_gz.len());
        deb.extend_from_slice(ar_hdr.as_bytes());
        deb.extend_from_slice(&tar_gz);

        let files = extract_deb_tweak_files(&deb, "demo.deb").unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].app_rel_path, "Frameworks/DemoTweak.dylib");
        assert_eq!(
            files[0].lc_install_name.as_deref(),
            Some("@executable_path/Frameworks/DemoTweak.dylib")
        );
        // Verify CydiaSubstrate ref was remapped to @rpath
        let (_, _, _, refs) = parse_slice_64(&files[0].bytes, 0, files[0].bytes.len()).unwrap();
        assert!(refs.iter().any(|r| r == "@rpath/CydiaSubstrate.framework/CydiaSubstrate"));
    }

    #[test]
    fn unpacks_deb_with_lzma_tar() {
        let dylib = make_synthetic_macho64();

        let mut tar = vec![0u8; 512];
        let path = b"./Library/MobileSubstrate/DynamicLibraries/LzmaTweak.dylib";
        tar[..path.len()].copy_from_slice(path);
        tar[100..107].copy_from_slice(b"0000644");
        let size_oct = format!("{:011o}", dylib.len());
        tar[124..135].copy_from_slice(size_oct.as_bytes());
        tar[156] = b'0';
        tar[257..263].copy_from_slice(b"ustar\0");
        tar.extend_from_slice(&dylib);
        let pad = (512 - (dylib.len() % 512)) % 512;
        tar.extend(std::iter::repeat_n(0u8, pad + 1024));

        let mut tar_lzma = Vec::new();
        lzma_rs::lzma_compress(&mut std::io::Cursor::new(&tar), &mut tar_lzma).unwrap();

        let mut deb = Vec::from(AR_MAGIC);
        let ar_hdr = format!(
            "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n",
            "data.tar.lzma",
            "0",
            "0",
            "0",
            "100644",
            tar_lzma.len()
        );
        deb.extend_from_slice(ar_hdr.as_bytes());
        deb.extend_from_slice(&tar_lzma);

        let files = extract_deb_tweak_files(&deb, "lzma_demo.deb").unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].app_rel_path, "Frameworks/LzmaTweak.dylib");
    }

    #[test]
    fn remaps_libsubstrate_short_slot_and_framework_main_binary() {
        let mut fw_bin = make_synthetic_macho64();
        inject_load_dylib_bytes(&mut fw_bin, "/usr/lib/libsubstrate.dylib", false).unwrap();

        let mut tar = vec![0u8; 512];
        let path = b"./Library/Frameworks/DemoFW.framework/DemoFW";
        tar[..path.len()].copy_from_slice(path);
        tar[100..107].copy_from_slice(b"0000755");
        let size_oct = format!("{:011o}", fw_bin.len());
        tar[124..135].copy_from_slice(size_oct.as_bytes());
        tar[156] = b'0';
        tar[257..263].copy_from_slice(b"ustar\0");
        tar.extend_from_slice(&fw_bin);
        let pad = (512 - (fw_bin.len() % 512)) % 512;
        tar.extend(std::iter::repeat_n(0u8, pad + 1024));

        let mut deb = Vec::from(AR_MAGIC);
        let ar_hdr = format!(
            "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n",
            "data.tar", "0", "0", "0", "100644", tar.len()
        );
        deb.extend_from_slice(ar_hdr.as_bytes());
        deb.extend_from_slice(&tar);

        let files = extract_deb_tweak_files(&deb, "fw_demo.deb").unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].app_rel_path, "Frameworks/DemoFW.framework/DemoFW");
        let (_, _, _, refs) = parse_slice_64(&files[0].bytes, 0, files[0].bytes.len()).unwrap();
        assert!(refs.iter().any(|r| r == "@rpath/libsubstrate.dylib"));
    }

    #[test]
    fn rejects_deb_tar_drive_letter_and_traversal() {
        let mut tar = vec![0u8; 512];
        let path = b"C:/Windows/Evil.dylib";
        tar[..path.len()].copy_from_slice(path);
        tar[100..107].copy_from_slice(b"0000644");
        tar[124..135].copy_from_slice(b"00000000004");
        tar[156] = b'0';
        tar[257..263].copy_from_slice(b"ustar\0");
        tar.extend_from_slice(b"evil");
        tar.extend(std::iter::repeat_n(0u8, 508 + 1024));

        let mut deb = Vec::from(AR_MAGIC);
        let ar_hdr = format!(
            "{:<16}{:<12}{:<6}{:<6}{:<8}{:<10}`\n",
            "data.tar", "0", "0", "0", "100644", tar.len()
        );
        deb.extend_from_slice(ar_hdr.as_bytes());
        deb.extend_from_slice(&tar);

        let err = extract_deb_tweak_files(&deb, "evil.deb").unwrap_err();
        assert!(err.contains("Path traversal rejected"));
    }
}
