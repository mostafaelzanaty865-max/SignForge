from __future__ import annotations

import base64
import os
import plistlib
import shutil
import stat
import struct
import zipfile
import zlib
from pathlib import Path
from typing import Any

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

_MACHO_CPU_TYPES = {
    0x0100000C: "arm64",
    0x0200000C: "arm64_32",
    0x0000000C: "armv7",
    0x01000007: "x86_64",
    0x00000007: "i386",
}


def _as_list(val: Any) -> list[Any]:
    if isinstance(val, (list, tuple)):
        return list(val)
    return [val] if val is not None else []


def _format_macho_cpu(cputype: int, cpusubtype: int = 0) -> str:
    if cputype == 0x0100000C and (cpusubtype & 0x00FFFFFF) == 2:
        return "arm64e"
    return _MACHO_CPU_TYPES.get(cputype, hex(cputype))


def dump_plist_preserving_format(raw_bytes: bytes, data: dict[str, Any]) -> bytes:
    """Serialize plist preserving bplist00 format and safely falling back to binary if XML fails."""
    if raw_bytes.startswith(b"bplist00"):
        return plistlib.dumps(data, fmt=plistlib.FMT_BINARY)
    try:
        return plistlib.dumps(data, fmt=plistlib.FMT_XML)
    except (ValueError, TypeError):
        return plistlib.dumps(data, fmt=plistlib.FMT_BINARY)


def _remove_path(target: Path) -> None:
    """Remove a file, symlink, or directory tree safely on Windows (including read-only entries)."""
    if not target.exists() and not target.is_symlink():
        return
    if target.is_symlink() or target.is_file():
        try:
            os.chmod(target, stat.S_IWRITE | stat.S_IREAD)
        except OSError:
            pass
        target.unlink(missing_ok=True)
        return

    def _on_rm_error(func: Any, path_str: str, _exc: Any) -> None:
        try:
            os.chmod(path_str, stat.S_IWRITE | stat.S_IREAD)
            func(path_str)
        except OSError:
            pass

    shutil.rmtree(target, onerror=_on_rm_error)


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def _unfilter_scanlines(raw: bytes, width: int, height: int, bpp: int) -> bytearray:
    stride = width * bpp
    expected = height * (1 + stride)
    if len(raw) < expected:
        raise ValueError("Truncated PNG scanline data")
    out = bytearray(height * stride)
    prev = bytearray(stride)
    pos = 0
    for y in range(height):
        flt = raw[pos]
        pos += 1
        row = bytearray(raw[pos : pos + stride])
        pos += stride
        if flt == 1:  # Sub
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif flt == 2:  # Up
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 0xFF
        elif flt == 3:  # Average
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif flt == 4:  # Paeth
            for i in range(stride):
                left = row[i - bpp] if i >= bpp else 0
                up = prev[i]
                up_left = prev[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + _paeth(left, up, up_left)) & 0xFF
        out[y * stride : (y + 1) * stride] = row
        prev = row
    return out


def _make_png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    return (
        struct.pack(">I", len(data))
        + chunk_type
        + data
        + struct.pack(">I", zlib.crc32(chunk_type + data) & 0xFFFFFFFF)
    )


def uncrush_ios_png(png_bytes: bytes) -> bytes:
    """Convert Apple CgBI-optimized iOS PNG icons into standard browser-renderable PNGs."""
    if not png_bytes.startswith(PNG_SIGNATURE):
        return png_bytes

    pos = 8
    is_cgbi = False
    ihdr_data: bytes | None = None
    idat_parts: list[bytes] = []
    other_chunks: list[tuple[bytes, bytes]] = []

    while pos + 12 <= len(png_bytes):
        length = struct.unpack(">I", png_bytes[pos : pos + 4])[0]
        if pos + 12 + length > len(png_bytes):
            return png_bytes
        ctype = png_bytes[pos + 4 : pos + 8]
        cdata = png_bytes[pos + 8 : pos + 8 + length]
        pos += 12 + length

        if ctype == b"CgBI":
            is_cgbi = True
        elif ctype == b"IHDR":
            ihdr_data = cdata
        elif ctype == b"IDAT":
            idat_parts.append(cdata)
        elif ctype == b"IEND":
            break
        else:
            other_chunks.append((ctype, cdata))

    if not is_cgbi or ihdr_data is None or len(ihdr_data) < 13:
        return png_bytes

    width, height, bit_depth, color_type = struct.unpack(">IIBB", ihdr_data[:10])
    interlace = ihdr_data[12]
    if (
        bit_depth != 8
        or color_type not in (2, 6)
        or interlace != 0
        or width <= 0
        or height <= 0
        or width > 2048
        or height > 2048
    ):
        return png_bytes

    bpp = 4 if color_type == 6 else 3
    max_raw = height * (1 + width * bpp)
    try:
        dec = zlib.decompressobj(-15)
        raw_scanlines = dec.decompress(b"".join(idat_parts), max_raw + 1)
        if len(raw_scanlines) > max_raw:
            return png_bytes
        pixels = _unfilter_scanlines(raw_scanlines, width, height, bpp)
    except Exception:
        return png_bytes

    stride = width * bpp
    rebuilt = bytearray()
    for y in range(height):
        rebuilt.append(0)  # Filter None
        row_start = y * stride
        for x in range(width):
            idx = row_start + x * bpp
            b = pixels[idx]
            g = pixels[idx + 1]
            r = pixels[idx + 2]
            if bpp == 4:
                a = pixels[idx + 3]
                if 0 < a < 255:
                    r = min(255, (r * 255) // a)
                    g = min(255, (g * 255) // a)
                    b = min(255, (b * 255) // a)
                rebuilt.extend((r, g, b, a))
            else:
                rebuilt.extend((r, g, b))

    compressed = zlib.compress(bytes(rebuilt), level=6)
    result = bytearray(PNG_SIGNATURE)
    result.extend(_make_png_chunk(b"IHDR", ihdr_data))
    result.extend(_make_png_chunk(b"IDAT", compressed))
    result.extend(_make_png_chunk(b"IEND", b""))
    return bytes(result)


def parse_macho_architectures(header_bytes: bytes) -> list[str]:
    if len(header_bytes) < 16:
        return []
    magic = struct.unpack_from(">I", header_bytes, 0)[0]
    archs: list[str] = []

    if magic in (0xCAFEBABE, 0xBEBAFECA):  # Universal FAT32 (big / little endian, 20-byte records)
        endian = ">" if magic == 0xCAFEBABE else "<"
        nfat = struct.unpack_from(f"{endian}I", header_bytes, 4)[0]
        for i in range(min(nfat, 16)):
            off = 8 + i * 20
            if off + 8 <= len(header_bytes):
                cputype, cpusubtype = struct.unpack_from(f"{endian}II", header_bytes, off)
                archs.append(_format_macho_cpu(cputype, cpusubtype))
    elif magic in (0xCAFEBABF, 0xBFBAFECA):  # Universal FAT64 (big / little endian, 32-byte records)
        endian = ">" if magic == 0xCAFEBABF else "<"
        nfat = struct.unpack_from(f"{endian}I", header_bytes, 4)[0]
        for i in range(min(nfat, 16)):
            off = 8 + i * 32
            if off + 8 <= len(header_bytes):
                cputype, cpusubtype = struct.unpack_from(f"{endian}II", header_bytes, off)
                archs.append(_format_macho_cpu(cputype, cpusubtype))
    elif magic in (0xCFFAEDFE, 0xCEFAEDFE):  # Little-endian Mach-O 64/32
        cputype, cpusubtype = struct.unpack_from("<II", header_bytes, 4)
        archs.append(_format_macho_cpu(cputype, cpusubtype))
    elif magic in (0xFEEDFACF, 0xFEEDFACE):  # Big-endian Mach-O 64/32
        cputype, cpusubtype = struct.unpack_from(">II", header_bytes, 4)
        archs.append(_format_macho_cpu(cputype, cpusubtype))

    return list(dict.fromkeys(archs))


def inspect_ipa(ipa_path: str | Path) -> dict[str, Any]:
    path = Path(ipa_path)
    if not path.is_file():
        raise FileNotFoundError(f"IPA file not found: {path}")

    with zipfile.ZipFile(path, "r") as zf:
        names = zf.namelist()
        names_set = set(names)
        app_dirs = sorted(
            {
                "/".join(n.split("/")[:2]) + "/"
                for n in names
                if n.startswith("Payload/")
                and len(n.split("/")) >= 2
                and n.split("/")[1].endswith(".app")
                and not n.split("/")[1].startswith("._")
            }
        )
        app_dirs = [d for d in app_dirs if (d + "Info.plist") in names_set] or app_dirs
        if not app_dirs:
            raise ValueError("Invalid IPA archive: no Payload/*.app bundle found")

        app_prefix = app_dirs[0]
        info_plist_member = app_prefix + "Info.plist"
        if info_plist_member not in names_set:
            raise ValueError(f"Missing Info.plist inside {app_prefix}")

        plist = plistlib.loads(zf.read(info_plist_member))
        if not isinstance(plist, dict):
            raise ValueError(f"Invalid Info.plist inside {app_prefix}: root element is not a dictionary")
        executable_name = str(plist.get("CFBundleExecutable") or "")
        archs: list[str] = []
        if executable_name and (app_prefix + executable_name) in names_set:
            with zf.open(app_prefix + executable_name) as exe_fp:
                archs = parse_macho_architectures(exe_fp.read(512))

        frameworks = sorted(
            {
                n[len(app_prefix + "Frameworks/") :].split("/")[0]
                for n in names
                if n.startswith(app_prefix + "Frameworks/") and n != app_prefix + "Frameworks/"
            }
        )
        plugins = sorted(
            {
                n[len(app_prefix + "PlugIns/") :].split("/")[0]
                for n in names
                if n.startswith(app_prefix + "PlugIns/") and n != app_prefix + "PlugIns/"
            }
        )
        watch_prefix = app_prefix + "Watch/"
        watch_apps = sorted(
            {
                n[len(watch_prefix) :].split("/")[0]
                for n in names
                if n.startswith(watch_prefix)
                and n[len(watch_prefix) :].split("/")[0].endswith(".app")
                and not n[len(watch_prefix) :].split("/")[0].startswith("._")
            }
        )
        watch_appex = sorted(
            {
                "/".join(n[len(watch_prefix) :].split("/")[:3])
                for n in names
                if n.startswith(watch_prefix)
                and len(n[len(watch_prefix) :].split("/")) >= 3
                and n[len(watch_prefix) :].split("/")[1] == "PlugIns"
                and n[len(watch_prefix) :].split("/")[2].endswith(".appex")
            }
        )
        has_watch = bool(watch_apps) or any(n.startswith(watch_prefix) for n in names)

        # Find highest resolution app icon PNG in root of .app (checking Info.plist CFBundleIcons too)
        icon_b64: str | None = None
        plist_icon_prefixes: list[str] = []
        for icons_key in ("CFBundleIcons", "CFBundleIcons~ipad"):
            icons_dict = plist.get(icons_key)
            if not isinstance(icons_dict, dict):
                continue
            primary = icons_dict.get("CFBundlePrimaryIcon")
            if not isinstance(primary, dict):
                continue
            raw_files = primary.get("CFBundleIconFiles")
            if isinstance(raw_files, str) and raw_files.strip():
                plist_icon_prefixes.append(raw_files.strip())
            elif isinstance(raw_files, (list, tuple)):
                plist_icon_prefixes.extend(str(x) for x in raw_files if x)
            icon_name = primary.get("CFBundleIconName")
            if isinstance(icon_name, str) and icon_name.strip():
                plist_icon_prefixes.append(icon_name.strip())

        icon_candidates = [
            n
            for n in names
            if n.startswith(app_prefix)
            and "/" not in n[len(app_prefix) :]
            and n.lower().endswith(".png")
            and (
                "icon" in n.lower()
                or "appicon" in n.lower()
                or any(n[len(app_prefix) :].startswith(pref) for pref in plist_icon_prefixes if pref)
            )
        ]
        # Prefer @3x, then larger file size
        icon_candidates.sort(
            key=lambda n: (
                1 if "@3x" in n else (0.5 if "@2x" in n else 0),
                zf.getinfo(n).file_size,
            ),
            reverse=True,
        )
        if icon_candidates:
            try:
                raw_icon = zf.read(icon_candidates[0])
                clean_png = uncrush_ios_png(raw_icon)
                icon_b64 = "data:image/png;base64," + base64.b64encode(clean_png).decode("ascii")
            except Exception:
                icon_b64 = None

        display_name = (
            plist.get("CFBundleDisplayName")
            or plist.get("CFBundleName")
            or Path(app_prefix.rstrip("/")).stem
        )

        # Calculate estimated App ID slots required (main app + each .appex plugin + Watch app/extensions)
        appex_plugins = [p for p in plugins if p.endswith(".appex")]
        watch_slot_count = len(watch_apps) + len(watch_appex)

        return {
            "file_path": str(path.resolve()),
            "file_name": path.name,
            "file_size_bytes": path.stat().st_size,
            "app_bundle_name": Path(app_prefix.rstrip("/")).name,
            "display_name": str(display_name),
            "bundle_id": str(plist.get("CFBundleIdentifier", "")),
            "version": str(plist.get("CFBundleShortVersionString", "1.0")),
            "build_number": str(plist.get("CFBundleVersion", "1")),
            "minimum_os_version": str(plist.get("MinimumOSVersion", "14.0")),
            "executable": str(executable_name),
            "architectures": archs,
            "device_family": _as_list(plist.get("UIDeviceFamily")),
            "file_sharing_enabled": bool(plist.get("UIFileSharingEnabled", False)),
            "supported_devices": _as_list(plist.get("UISupportedDevices")),
            "frameworks": frameworks,
            "plugins": plugins,
            "app_extensions_count": len(appex_plugins),
            "watch_bundles_count": watch_slot_count,
            "estimated_app_ids_needed": 1 + len(appex_plugins) + watch_slot_count,
            "has_watch_app": has_watch,
            "icon_b64": icon_b64,
        }


def patch_app_bundle(app_dir: str | Path, options: dict[str, Any] | None) -> list[str]:
    """Apply user-selected Info.plist & bundle patches inside an unpacked Payload/*.app folder."""
    if not options:
        return []
    app_path = Path(app_dir)
    info_path = app_path / "Info.plist"
    if not info_path.is_file():
        raise FileNotFoundError(f"Info.plist not found in {app_path}")

    applied: list[str] = []
    raw_info_bytes = info_path.read_bytes()
    plist = plistlib.loads(raw_info_bytes)
    if not isinstance(plist, dict):
        raise ValueError(f"Invalid Info.plist in {app_path}: root element is not a dictionary")

    new_name = (options.get("display_name") or "").strip()
    if new_name:
        plist["CFBundleDisplayName"] = new_name
        plist["CFBundleName"] = new_name
        applied.append(f"Set display name -> {new_name}")

    new_bundle_id = (options.get("bundle_id") or "").strip()
    old_bundle_id = str(plist.get("CFBundleIdentifier") or "")
    keep_plugins = {
        str(k).strip().lower()
        for k in (options.get("keep_plugins") or [])
        if isinstance(k, str) and str(k).strip()
    }
    if new_bundle_id:
        plist["CFBundleIdentifier"] = new_bundle_id
        applied.append(f"Set CFBundleIdentifier -> {new_bundle_id}")
        # Keep nested .appex plugin bundle IDs prefixed with the new parent bundle ID if not stripped (or selectively kept)
        if not options.get("strip_plugins") or keep_plugins:
            plugins_dir = app_path / "PlugIns"
            if plugins_dir.is_dir():
                for ext_plist_path in plugins_dir.glob("*.appex/Info.plist"):
                    ext_dir_name = ext_plist_path.parent.name.lower()
                    if options.get("strip_plugins") and ext_dir_name not in keep_plugins:
                        continue
                    try:
                        ext_raw = ext_plist_path.read_bytes()
                        ext_plist = plistlib.loads(ext_raw)
                        if not isinstance(ext_plist, dict):
                            continue
                        ext_bid = str(ext_plist.get("CFBundleIdentifier") or "")
                        if old_bundle_id and ext_bid.lower().startswith(old_bundle_id.lower() + "."):
                            suffix = ext_bid[len(old_bundle_id) :]
                            ext_plist["CFBundleIdentifier"] = new_bundle_id + suffix
                        elif "." in ext_bid:
                            ext_plist["CFBundleIdentifier"] = f"{new_bundle_id}.{ext_bid.rsplit('.', 1)[-1]}"
                        else:
                            ext_plist["CFBundleIdentifier"] = f"{new_bundle_id}.{ext_plist_path.parent.stem}"
                        ext_plist_path.write_bytes(dump_plist_preserving_format(ext_raw, ext_plist))
                    except Exception:
                        continue
        if not options.get("strip_watch"):
            watch_dir = app_path / "Watch"
            if watch_dir.is_dir():
                for w_plist_path in watch_dir.glob("*.app/Info.plist"):
                    try:
                        w_raw = w_plist_path.read_bytes()
                        w_plist = plistlib.loads(w_raw)
                        if not isinstance(w_plist, dict):
                            continue
                        if "WKCompanionAppBundleIdentifier" in w_plist:
                            w_plist["WKCompanionAppBundleIdentifier"] = new_bundle_id
                        w_bid = str(w_plist.get("CFBundleIdentifier") or "")
                        if old_bundle_id and w_bid.lower().startswith(old_bundle_id.lower() + "."):
                            w_plist["CFBundleIdentifier"] = new_bundle_id + w_bid[len(old_bundle_id) :]
                        w_plist_path.write_bytes(dump_plist_preserving_format(w_raw, w_plist))
                    except Exception:
                        continue

    new_version = (options.get("version") or "").strip()
    if new_version:
        plist["CFBundleShortVersionString"] = new_version
        applied.append(f"Set version -> {new_version}")

    new_min_os = (options.get("minimum_os_version") or "").strip()
    if new_min_os:
        plist["MinimumOSVersion"] = new_min_os
        applied.append(f"Set MinimumOSVersion -> {new_min_os}")

    if options.get("enable_file_sharing"):
        plist["UIFileSharingEnabled"] = True
        plist["LSSupportsOpeningDocumentsInPlace"] = True
        applied.append("Enabled iTunes/Files document sharing")

    if options.get("remove_supported_devices"):
        if "UISupportedDevices" in plist:
            plist.pop("UISupportedDevices", None)
            applied.append("Removed UISupportedDevices hardware restriction")

    if options.get("strip_plugins"):
        plugins_dir = app_path / "PlugIns"
        if plugins_dir.exists() or plugins_dir.is_symlink():
            if keep_plugins and plugins_dir.is_dir():
                removed_exts: list[str] = []
                kept_exts: list[str] = []
                for child in list(plugins_dir.iterdir()):
                    if child.name.lower() in keep_plugins:
                        kept_exts.append(child.name)
                    else:
                        _remove_path(child)
                        removed_exts.append(child.name)
                if kept_exts:
                    applied.append(f"Preserved PlugIns/{', '.join(kept_exts)} for Multitask mode")
                if removed_exts:
                    applied.append(f"Stripped unused PlugIns ({', '.join(removed_exts)})")
            else:
                _remove_path(plugins_dir)
                applied.append("Stripped PlugIns/ app extensions (saves weekly App IDs)")

    if options.get("strip_watch"):
        watch_dir = app_path / "Watch"
        if watch_dir.exists() or watch_dir.is_symlink():
            _remove_path(watch_dir)
            applied.append("Stripped Watch/ companion bundle")

    inject_paths = options.get("inject_dylibs") or []
    if inject_paths:
        fw_dir = app_path / "Frameworks"
        fw_dir.mkdir(exist_ok=True)
        for src_str in inject_paths:
            if not isinstance(src_str, str) or not src_str.strip():
                continue
            cleaned_src = src_str.strip()
            if cleaned_src.startswith("\\\\") or cleaned_src.startswith("//"):
                raise ValueError(f"Network/UNC paths are not permitted for dylib injection: {cleaned_src}")
            src = Path(cleaned_src)
            if not src.exists():
                raise FileNotFoundError(f"Inject payload not found: {src}")
            low_name = src.name.lower()
            if src.is_dir():
                if not low_name.endswith(".framework"):
                    raise ValueError(f"Unsupported directory inject payload (expected .framework): {src.name}")
            else:
                if not low_name.endswith(".dylib"):
                    raise ValueError(f"Unsupported file inject payload (expected .dylib): {src.name}")
            dst = fw_dir / src.name
            if dst.exists() or dst.is_symlink():
                _remove_path(dst)
            if src.is_dir():
                shutil.copytree(src, dst)
                for item in dst.rglob("*"):
                    try:
                        os.chmod(item, 0o777 if item.is_dir() else 0o666)
                    except OSError:
                        pass
            else:
                shutil.copy2(src, dst)
                try:
                    os.chmod(dst, 0o666)
                except OSError:
                    pass
            applied.append(
                f"Copied payload into Frameworks/{src.name} (embedded for signing; requires LC_LOAD_DYLIB or host loader)"
            )

    info_path.write_bytes(dump_plist_preserving_format(raw_info_bytes, plist))
    return applied


def detect_special_app_in_ipa(ipa_path: str | Path) -> str | None:
    """Detect SideStore, LiveContainer, or combined LiveContainer+SideStore bundles."""
    try:
        with zipfile.ZipFile(ipa_path, "r") as zf:
            names = zf.namelist()
            names_set = set(names)
            app_dirs = sorted(
                {
                    "/".join(n.split("/")[:2]) + "/"
                    for n in names
                    if n.startswith("Payload/")
                    and len(n.split("/")) >= 2
                    and n.split("/")[1].endswith(".app")
                    and not n.split("/")[1].startswith("._")
                }
            )
            app_dirs = [d for d in app_dirs if (d + "Info.plist") in names_set] or app_dirs
            if not app_dirs:
                return None
            app_prefix = app_dirs[0]
            info_member = app_prefix + "Info.plist"
            if info_member not in names_set:
                return None
            plist = plistlib.loads(zf.read(info_member))
            bid = str(plist.get("CFBundleIdentifier") or "")
            if bid.startswith("com.signforge.mobile"):
                return "signforge_mobile"
            if bid.startswith("com.SideStore.SideStore"):
                return "sidestore"
            # Check for embedded SignForge Mobile (SignForge All-in-One Container) or SideStoreApp.framework
            for member in names:
                if member.startswith(app_prefix + "Frameworks/") and member.endswith(".framework/Info.plist"):
                    try:
                        fw_pl = plistlib.loads(zf.read(member))
                        if fw_pl.get("SFSignForgeEmbedded") is True:
                            return "signforge_allinone"
                        if str(fw_pl.get("CFBundleIdentifier") or "").startswith("com.SideStore.SideStore"):
                            return "sidestore_lc"
                    except Exception:
                        continue
            if bid.startswith("com.kdt.livecontainer"):
                return "livecontainer"
    except Exception:
        return None
    return None
