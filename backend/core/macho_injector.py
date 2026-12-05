# Copyright (c) 2026 Mostafa Elzanaty
# SPDX-License-Identifier: GPL-3.0-or-later

"""Pure-Python Mach-O ARM64/Fat LC_LOAD_DYLIB injector and Debian .deb tweak unpacker.

Allows SignForge Desktop (Windows, macOS, and Linux) to inject `.dylib`, `.deb`,
`.framework`, and `.bundle` payloads into an iOS `.app` bundle and wire real
`LC_LOAD_DYLIB` / `LC_LOAD_WEAK_DYLIB` Mach-O load commands into the main
executable — with zero macOS-only CLI dependencies (`optool` / `insert_dylib`).
"""

from __future__ import annotations

import io
import os
import shutil
import stat
import struct
import tarfile
from dataclasses import dataclass, field
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0000000C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_ID_DYLIB = 0x0000000D

_AR_MAGIC = b"!<arch>\n"
_MAX_DEB_MEMBER_BYTES = 128 * 1024 * 1024  # 128 MB safety cap per tar entry
_MAX_DEB_TAR_BYTES = 256 * 1024 * 1024     # 256 MB cap for decompressed data.tar
_MAX_DEB_TOTAL_BYTES = 512 * 1024 * 1024   # 512 MB cumulative cap across all extracted entries
_MAX_DEB_FILES = 4096

# Common legacy jailbreak paths that can be safely remapped in-place (each target <= legacy length)
_LEGACY_SUBSTRATE_MAP: dict[bytes, bytes] = {
    b"/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate": b"@rpath/CydiaSubstrate.framework/CydiaSubstrate",
    b"/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate": b"@rpath/CydiaSubstrate.framework/CydiaSubstrate",
    b"/usr/lib/libsubstrate.dylib": b"@rpath/libsubstrate.dylib",
    b"/var/jb/usr/lib/libsubstrate.dylib": b"@rpath/libsubstrate.dylib",
}


@dataclass
class ExtractedTweak:
    source_name: str
    dylibs: list[Path] = field(default_factory=list)
    frameworks: list[Path] = field(default_factory=list)
    bundles: list[Path] = field(default_factory=list)


def _align8(size: int) -> int:
    return (size + 7) & ~7


def _parse_load_commands_64(buf: bytearray, slice_offset: int, slice_size: int) -> tuple[int, int, int, list[str]]:
    """Return (ncmds, sizeofcmds, min_section_offset, existing_dylib_paths) for a 64-bit Mach-O slice."""
    if slice_offset < 0 or slice_size < 32 or slice_offset + slice_size > len(buf):
        raise ValueError("Mach-O 64-bit slice truncated")
    magic, _cputype, _cpusubtype, _filetype, ncmds, sizeofcmds, _flags, _reserved = struct.unpack_from(
        "<IIIIIIII", buf, slice_offset
    )
    if magic != MH_MAGIC_64:
        raise ValueError(f"Unsupported Mach-O magic 0x{magic:08x} (expected 64-bit little-endian MH_MAGIC_64)")

    cmd_cursor = slice_offset + 32
    cmd_end = cmd_cursor + sizeofcmds
    if cmd_end > slice_offset + slice_size:
        raise ValueError("Mach-O sizeofcmds exceeds slice bounds")

    existing_dylibs: list[str] = []
    min_section_off = slice_size

    for _ in range(ncmds):
        if cmd_cursor + 8 > cmd_end:
            raise ValueError("Truncated Mach-O load command")
        cmd, cmdsize = struct.unpack_from("<II", buf, cmd_cursor)
        if cmdsize < 8 or cmd_cursor + cmdsize > cmd_end:
            raise ValueError(f"Invalid Mach-O load command size {cmdsize}")

        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_ID_DYLIB) and cmdsize >= 24:
            name_off = struct.unpack_from("<I", buf, cmd_cursor + 8)[0]
            if 24 <= name_off < cmdsize:
                raw_name = bytes(buf[cmd_cursor + name_off : cmd_cursor + cmdsize])
                nul_idx = raw_name.find(b"\x00")
                if nul_idx != -1:
                    raw_name = raw_name[:nul_idx]
                existing_dylibs.append(raw_name.decode("utf-8", errors="replace"))

        elif cmd == LC_SEGMENT_64 and cmdsize >= 72:
            segname = bytes(buf[cmd_cursor + 8 : cmd_cursor + 24]).split(b"\x00", 1)[0]
            fileoff, filesize, _maxprot, _initprot, nsects, _sflags = struct.unpack_from(
                "<QQIIII", buf, cmd_cursor + 40
            )
            # Only consider non-zero file-backed sections when measuring header padding
            sect_cursor = cmd_cursor + 72
            for _s in range(nsects):
                if sect_cursor + 80 > cmd_cursor + cmdsize:
                    break
                sect_size, sect_offset = struct.unpack_from("<QI", buf, sect_cursor + 40)
                if sect_size > 0 and sect_offset > 0 and sect_offset < min_section_off:
                    min_section_off = sect_offset
                sect_cursor += 80
            if segname != b"__PAGEZERO" and segname != b"__TEXT" and filesize > 0 and fileoff > 0:
                if fileoff < min_section_off:
                    min_section_off = fileoff

        cmd_cursor += cmdsize

    return ncmds, sizeofcmds, min_section_off, existing_dylibs


def _inject_slice_64(
    buf: bytearray,
    slice_offset: int,
    slice_size: int,
    install_name: str,
    *,
    weak: bool = False,
) -> bool:
    """Insert LC_LOAD_DYLIB into a single 64-bit Mach-O slice. Returns True if newly inserted."""
    ncmds, sizeofcmds, min_section_off, existing = _parse_load_commands_64(buf, slice_offset, slice_size)
    if install_name in existing:
        return False

    name_bytes = install_name.encode("utf-8") + b"\x00"
    cmdsize = _align8(24 + len(name_bytes))
    padded_name = name_bytes + b"\x00" * (cmdsize - 24 - len(name_bytes))

    insert_rel_off = 32 + sizeofcmds
    if insert_rel_off + cmdsize > min_section_off:
        raise ValueError(
            f"Not enough Mach-O header padding to inject {install_name} "
            f"(need {cmdsize} bytes, available {max(0, min_section_off - insert_rel_off)} bytes)"
        )

    cmd_code = LC_LOAD_WEAK_DYLIB if weak else LC_LOAD_DYLIB
    # dylib_command: cmd, cmdsize, name.offset(24), timestamp(2), current_version(1.0.0), compatibility_version(1.0.0)
    lc_bytes = struct.pack("<IIIIII", cmd_code, cmdsize, 24, 2, 0x00010000, 0x00010000) + padded_name

    abs_off = slice_offset + insert_rel_off
    buf[abs_off : abs_off + cmdsize] = lc_bytes
    struct.pack_into("<II", buf, slice_offset + 16, ncmds + 1, sizeofcmds + cmdsize)
    return True


def _iter_fat_slices(buf: bytearray) -> list[tuple[int, int]] | None:
    """Return [(offset, size), ...] for valid FAT32/FAT64 universal Mach-O binaries, or None if not Fat."""
    if len(buf) < 8:
        return None
    magic_be = struct.unpack_from(">I", buf, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_CIGAM):
        endian = ">" if magic_be == FAT_MAGIC else "<"
        is_64 = False
        stride = 20
    elif magic_be in (FAT_MAGIC_64, FAT_CIGAM_64):
        endian = ">" if magic_be == FAT_MAGIC_64 else "<"
        is_64 = True
        stride = 32
    else:
        return None

    nfat = struct.unpack_from(f"{endian}I", buf, 4)[0]
    if nfat == 0 or nfat > 16:
        raise ValueError(f"Invalid Fat Mach-O architecture count: {nfat}")
    slices: list[tuple[int, int]] = []
    for i in range(nfat):
        entry_off = 8 + i * stride
        if entry_off + stride > len(buf):
            raise ValueError("Truncated Fat Mach-O header")
        if is_64:
            _cpu, _sub, offset, size, _align, _res = struct.unpack_from(f"{endian}IIQQII", buf, entry_off)
        else:
            _cpu, _sub, offset, size, _align = struct.unpack_from(f"{endian}IIIII", buf, entry_off)
        if offset + size > len(buf):
            raise ValueError("Fat Mach-O slice exceeds file bounds")
        slices.append((offset, size))
    return slices


def list_macho_load_dylibs(binary_path: str | Path) -> list[str]:
    """Return all LC_LOAD_DYLIB / LC_LOAD_WEAK_DYLIB paths recorded in a 64-bit or Fat Mach-O."""
    raw = bytearray(Path(binary_path).read_bytes())
    if len(raw) < 32:
        return []
    magic_le = struct.unpack_from("<I", raw, 0)[0]
    found: list[str] = []

    if magic_le == MH_MAGIC_64:
        _, _, _, dylibs = _parse_load_commands_64(raw, 0, len(raw))
        return dylibs

    slices = _iter_fat_slices(raw)
    if slices is not None:
        for offset, size in slices:
            if size >= 32 and struct.unpack_from("<I", raw, offset)[0] == MH_MAGIC_64:
                _, _, _, dylibs = _parse_load_commands_64(raw, offset, size)
                for d in dylibs:
                    if d not in found:
                        found.append(d)
    return found


def inject_load_dylib(binary_path: str | Path, install_name: str, *, weak: bool = False) -> bool:
    """Inject an LC_LOAD_DYLIB (or LC_LOAD_WEAK_DYLIB) command into an ARM64 or Fat Mach-O binary.

    Returns True if at least one slice was patched, False if `install_name` was already present.
    """
    target = Path(binary_path)
    buf = bytearray(target.read_bytes())
    if len(buf) < 32:
        raise ValueError(f"File is too small to be a Mach-O binary: {target.name}")

    magic_le = struct.unpack_from("<I", buf, 0)[0]

    patched_any = False
    if magic_le == MH_MAGIC_64:
        patched_any = _inject_slice_64(buf, 0, len(buf), install_name, weak=weak)
    else:
        slices = _iter_fat_slices(buf)
        if slices is None:
            raise ValueError(f"Unrecognized Mach-O binary format in {target.name}")
        slices_64 = 0
        for offset, size in slices:
            if size >= 32 and struct.unpack_from("<I", buf, offset)[0] == MH_MAGIC_64:
                slices_64 += 1
                if _inject_slice_64(buf, offset, size, install_name, weak=weak):
                    patched_any = True
        if slices_64 == 0:
            raise ValueError("Fat Mach-O contains no 64-bit ARM64/x86_64 slice")

    if patched_any:
        target.write_bytes(bytes(buf))
    return patched_any


def remap_legacy_substrate_refs(dylib_path: str | Path) -> int:
    """Safely rewrite legacy jailbreak substrate load-command paths inside an injected Mach-O in-place.

    Replaces `/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate` with
    `@rpath/CydiaSubstrate.framework/CydiaSubstrate` and `/usr/lib/libsubstrate.dylib` with
    `@rpath/libsubstrate.dylib` using NUL padding so command sizes and binary offsets stay intact.
    """
    target = Path(dylib_path)
    raw = bytearray(target.read_bytes())
    if len(raw) < 32:
        return 0

    rewrites = 0

    def _patch_slice(slice_offset: int, slice_size: int) -> None:
        nonlocal rewrites
        if slice_offset < 0 or slice_size < 32 or slice_offset + slice_size > len(raw):
            return
        magic, _cpu, _sub, _ft, ncmds, sizeofcmds, _fl, _res = struct.unpack_from("<IIIIIIII", raw, slice_offset)
        if magic != MH_MAGIC_64:
            return
        cursor = slice_offset + 32
        end = cursor + sizeofcmds
        if end > slice_offset + slice_size:
            return
        for _ in range(ncmds):
            if cursor + 8 > end:
                break
            cmd, cmdsize = struct.unpack_from("<II", raw, cursor)
            if cmdsize < 8 or cursor + cmdsize > end:
                break
            if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB) and cmdsize >= 24:
                name_off = struct.unpack_from("<I", raw, cursor + 8)[0]
                if 24 <= name_off < cmdsize:
                    slot_len = cmdsize - name_off
                    cur_bytes = bytes(raw[cursor + name_off : cursor + cmdsize]).split(b"\x00", 1)[0]
                    replacement = _LEGACY_SUBSTRATE_MAP.get(cur_bytes)
                    if replacement and len(replacement) + 1 <= slot_len:
                        padded = replacement + b"\x00" * (slot_len - len(replacement))
                        raw[cursor + name_off : cursor + cmdsize] = padded
                        rewrites += 1
            cursor += cmdsize

    magic_le = struct.unpack_from("<I", raw, 0)[0]
    if magic_le == MH_MAGIC_64:
        _patch_slice(0, len(raw))
    else:
        try:
            slices = _iter_fat_slices(raw)
        except ValueError:
            slices = None
        if slices is not None:
            for off, sz in slices:
                if sz >= 32 and struct.unpack_from("<I", raw, off)[0] == MH_MAGIC_64:
                    _patch_slice(off, sz)

    if rewrites:
        target.write_bytes(bytes(raw))
    return rewrites


def _read_deb_data_tar(deb_path: Path) -> tuple[str, bytes]:
    """Parse a Debian `ar` archive and return (member_name, raw_bytes) for `data.tar*`."""
    data = deb_path.read_bytes()
    if not data.startswith(_AR_MAGIC):
        raise ValueError(f"{deb_path.name} is not a valid Debian .deb archive (missing ar header)")

    pos = len(_AR_MAGIC)
    while pos + 60 <= len(data):
        header = data[pos : pos + 60]
        pos += 60
        name = header[0:16].decode("ascii", errors="replace").strip().rstrip("/")
        size_str = header[48:58].decode("ascii", errors="replace").strip()
        try:
            size = int(size_str)
        except ValueError as exc:
            raise ValueError(f"Corrupted .deb member header in {deb_path.name}") from exc
        if size < 0 or pos + size > len(data):
            raise ValueError(f"Truncated .deb member '{name}' in {deb_path.name}")
        member_bytes = data[pos : pos + size]
        pos += size
        if pos % 2 == 1:
            pos += 1  # ar members are 2-byte aligned

        if name.startswith("data.tar"):
            return name, member_bytes

    raise ValueError(f"No data.tar.* payload found inside {deb_path.name}")


def extract_deb_tweak(deb_path: str | Path, staging_dir: str | Path) -> ExtractedTweak:
    """Safely unpack a Debian `.deb` package and collect all `.dylib`, `.framework`, and `.bundle` payloads."""
    src = Path(deb_path)
    out_root = Path(staging_dir)
    out_root.mkdir(parents=True, exist_ok=True)
    member_name, raw_tar = _read_deb_data_tar(src)

    mode = "r:*"
    tar_stream: io.BytesIO = io.BytesIO(raw_tar)
    if member_name.endswith(".zst"):
        decompressed: bytes | None = None
        # 1) Python 3.14+ stdlib compression.zstd
        try:
            from compression import zstd as _std_zstd  # type: ignore[import-not-found]

            with _std_zstd.ZstdFile(io.BytesIO(raw_tar), "rb") as zf:
                decompressed = zf.read(_MAX_DEB_TAR_BYTES + 1)
        except Exception:
            pass
        # 2) backports.zstd (bundled with pymobiledevice3 11+ on Windows/macOS/Linux!)
        if decompressed is None:
            try:
                from backports import zstd as _bp_zstd  # type: ignore[import-not-found]

                with _bp_zstd.ZstdFile(io.BytesIO(raw_tar), "rb") as zf:
                    decompressed = zf.read(_MAX_DEB_TAR_BYTES + 1)
            except Exception:
                pass
        # 3) Optional zstandard wheel
        if decompressed is None:
            try:
                import zstandard  # type: ignore[import-not-found]

                dctx = zstandard.ZstdDecompressor()
                with dctx.stream_reader(io.BytesIO(raw_tar)) as reader:
                    decompressed = reader.read(_MAX_DEB_TAR_BYTES + 1)
            except Exception:
                pass
        # 4) System zstd binary fallback (bundled on GitHub macOS/Linux & many dev setups)
        if decompressed is None:
            zstd_bin = shutil.which("zstd")
            if zstd_bin:
                import subprocess

                proc = subprocess.run(
                    [zstd_bin, "-d", "-c"],
                    input=raw_tar,
                    capture_output=True,
                    timeout=30,
                    creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                )
                if proc.returncode == 0 and proc.stdout:
                    decompressed = proc.stdout
        if decompressed is None:
            raise ValueError(
                f"{src.name} uses zstd compression ({member_name}). "
                "Install the `backports.zstd` / `zstandard` package or `zstd` CLI, or use SignForge Mobile / `signforge-cli` (built-in pure-Rust Zstd)."
            )
        if len(decompressed) > _MAX_DEB_TAR_BYTES:
            raise ValueError(f"Decompressed {member_name} exceeds safety cap ({_MAX_DEB_TAR_BYTES // (1024 * 1024)} MB)")
        tar_stream = io.BytesIO(decompressed)
        mode = "r:"

    extract_root = out_root / "_deb_tree"
    extract_root.mkdir(parents=True, exist_ok=True)
    resolved_root = extract_root.resolve()

    total_extracted_bytes = 0
    extracted_count = 0
    with tarfile.open(fileobj=tar_stream, mode=mode) as tf:
        for member in tf.getmembers():
            # Reject symlinks/hardlinks/special devices & path traversal
            if not (member.isfile() or member.isdir()):
                continue
            extracted_count += 1
            if extracted_count > _MAX_DEB_FILES:
                raise ValueError(f"Deb archive exceeds maximum entry count ({_MAX_DEB_FILES})")
            if member.size < 0 or member.size > _MAX_DEB_MEMBER_BYTES:
                raise ValueError(f"Deb entry exceeds safety cap ({member.name})")
            raw_norm = member.name.replace("\\", "/")
            norm_parts = [p for p in raw_norm.split("/") if p not in ("", ".")]
            if any(p == ".." or ":" in p for p in norm_parts):
                raise ValueError(f"Path traversal rejected in .deb archive: {member.name}")
            if not norm_parts:
                continue
            dest = (resolved_root / Path(*norm_parts)).resolve()
            if not dest.is_relative_to(resolved_root):
                raise ValueError(f"Path escape rejected in .deb archive: {member.name}")
            if member.isdir():
                dest.mkdir(parents=True, exist_ok=True)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                fobj = tf.extractfile(member)
                if fobj is not None:
                    data = fobj.read(_MAX_DEB_MEMBER_BYTES + 1)
                    if len(data) > _MAX_DEB_MEMBER_BYTES:
                        raise ValueError(f"Deb entry exceeds safety cap ({member.name})")
                    total_extracted_bytes += len(data)
                    if total_extracted_bytes > _MAX_DEB_TOTAL_BYTES:
                        raise ValueError(f"Deb archive exceeds total extraction limit ({_MAX_DEB_TOTAL_BYTES // (1024 * 1024)} MB)")
                    dest.write_bytes(data)

    result = ExtractedTweak(source_name=src.name)
    seen_fw_roots: set[Path] = set()
    seen_bundle_roots: set[Path] = set()

    # First collect .framework and .bundle directories
    for item in sorted(resolved_root.rglob("*")):
        if not item.is_dir():
            continue
        low = item.name.lower()
        if low.endswith(".framework") and not any(p in seen_fw_roots for p in item.parents):
            seen_fw_roots.add(item)
            result.frameworks.append(item)
        elif low.endswith(".bundle") and not any(p in seen_bundle_roots or p in seen_fw_roots for p in item.parents):
            seen_bundle_roots.add(item)
            result.bundles.append(item)

    # Next collect standalone .dylib files (outside already-captured .framework/.bundle trees)
    for item in sorted(resolved_root.rglob("*.dylib")):
        if not item.is_file():
            continue
        if any(p in seen_fw_roots or p in seen_bundle_roots for p in item.parents):
            continue
        result.dylibs.append(item)

    if not result.dylibs and not result.frameworks and not result.bundles:
        raise ValueError(f"No .dylib, .framework, or .bundle payloads found inside {src.name}")

    return result


def install_tweak_payloads_into_app(
    app_path: Path,
    executable_path: Path | None,
    payload_paths: list[str],
    staging_parent: Path,
) -> list[str]:
    """Copy `.dylib`, `.deb`, `.framework`, and `.bundle` payloads into `.app` and patch Mach-O LC_LOAD_DYLIB."""
    fw_dir = app_path / "Frameworks"
    fw_dir.mkdir(exist_ok=True)
    applied: list[str] = []
    has_macho_exec = bool(executable_path and executable_path.is_file() and executable_path.stat().st_size >= 32)

    def _copy_tree_writable(src_dir: Path, dst_dir: Path) -> None:
        if dst_dir.exists() or dst_dir.is_symlink():
            if dst_dir.is_symlink() or dst_dir.is_file():
                dst_dir.unlink(missing_ok=True)
            else:
                shutil.rmtree(dst_dir, ignore_errors=True)
        shutil.copytree(src_dir, dst_dir, symlinks=True)
        resolved_dst = dst_dir.resolve()
        for item in dst_dir.rglob("*"):
            if item.is_symlink():
                # Reject external symlinks escaping the copied framework/bundle tree
                try:
                    resolved_target = item.resolve()
                    if not resolved_target.is_relative_to(resolved_dst):
                        item.unlink(missing_ok=True)
                except OSError:
                    item.unlink(missing_ok=True)
                continue
            try:
                os.chmod(item, 0o755 if item.is_dir() else 0o644)
            except OSError:
                pass

    def _copy_dylib_and_link(dylib_src: Path) -> None:
        dst = fw_dir / dylib_src.name
        if dst.exists() or dst.is_symlink():
            try:
                os.chmod(dst, stat.S_IWRITE | stat.S_IREAD)
            except OSError:
                pass
            dst.unlink(missing_ok=True)
        shutil.copy2(dylib_src, dst)
        try:
            os.chmod(dst, 0o644)
        except OSError:
            pass
        remapped = remap_legacy_substrate_refs(dst)
        install_name = f"@executable_path/Frameworks/{dst.name}"
        suffix = f", remapped {remapped} substrate ref(s)" if remapped else ""
        if has_macho_exec and executable_path is not None:
            patched = inject_load_dylib(executable_path, install_name)
            if patched:
                applied.append(f"Injected {dst.name} -> LC_LOAD_DYLIB ({install_name}{suffix})")
            else:
                applied.append(f"Updated Frameworks/{dst.name} (LC_LOAD_DYLIB already present{suffix})")
        else:
            applied.append(f"Embedded Frameworks/{dst.name} (host loader / no Mach-O executable present{suffix})")

    def _copy_framework_and_link(fw_src: Path) -> None:
        dst = fw_dir / fw_src.name
        _copy_tree_writable(fw_src, dst)
        fw_stem = fw_src.stem
        inner_bin = dst / fw_stem
        if inner_bin.is_file():
            remap_legacy_substrate_refs(inner_bin)
        if has_macho_exec and executable_path is not None and inner_bin.is_file():
            install_name = f"@executable_path/Frameworks/{fw_src.name}/{fw_stem}"
            patched = inject_load_dylib(executable_path, install_name)
            if patched:
                applied.append(f"Injected {fw_src.name} -> LC_LOAD_DYLIB ({install_name})")
                return
        applied.append(f"Embedded {fw_src.name} into Frameworks/")

    for idx, src_str in enumerate(payload_paths):
        if not isinstance(src_str, str) or not src_str.strip():
            continue
        cleaned_src = src_str.strip()
        if cleaned_src.startswith("\\\\") or cleaned_src.startswith("//"):
            raise ValueError(f"Network/UNC paths are not permitted for tweak injection: {cleaned_src}")
        src = Path(cleaned_src)
        if not src.exists():
            raise FileNotFoundError(f"Tweak payload not found: {src}")
        low = src.name.lower()

        if src.is_dir():
            if low.endswith(".framework"):
                _copy_framework_and_link(src)
            elif low.endswith(".bundle"):
                _copy_tree_writable(src, app_path / src.name)
                applied.append(f"Bundled resources {src.name} into {app_path.name}")
            else:
                raise ValueError(f"Unsupported directory tweak payload (expected .framework or .bundle): {src.name}")
        elif low.endswith(".dylib"):
            _copy_dylib_and_link(src)
        elif low.endswith(".deb"):
            deb_stage = staging_parent / f"_deb_{idx}_{src.stem}"
            extracted = extract_deb_tweak(src, deb_stage)
            applied.append(
                f"Unpacked {src.name} ({len(extracted.dylibs)} dylib, "
                f"{len(extracted.frameworks)} framework, {len(extracted.bundles)} bundle)"
            )
            for bnd in extracted.bundles:
                _copy_tree_writable(bnd, app_path / bnd.name)
                applied.append(f"Bundled {bnd.name} from {src.name}")
            for fw in extracted.frameworks:
                _copy_framework_and_link(fw)
            for dl in extracted.dylibs:
                _copy_dylib_and_link(dl)
        else:
            raise ValueError(f"Unsupported tweak payload (expected .dylib, .deb, .framework, or .bundle): {src.name}")

    return applied
