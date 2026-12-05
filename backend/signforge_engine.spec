# -*- mode: python ; coding: utf-8 -*-
import importlib.metadata
import sys
from pathlib import Path
from PyInstaller.utils.hooks import collect_all, collect_data_files, collect_submodules, copy_metadata

root = Path(SPECPATH)
frontend_dist = (root.parent / "frontend" / "dist").resolve()

datas = [
    (str(root / "core" / "certs" / "apple_roots.pem"), "core/certs"),
    (str(root / "core" / "certs" / "apple_wwdr_g3.pem"), "core/certs"),
]
if not (frontend_dist / "index.html").is_file():
    raise SystemExit(f"Frontend dist missing at {frontend_dist}. Run 'npm run build' in frontend/ first.")
datas.append((str(frontend_dist), "frontend_dist"))

datas += collect_data_files("certifi")
datas += collect_data_files("pymobiledevice3")

_SKIP_META = {"pyinstaller", "pyinstaller-hooks-contrib", "pytest", "ipython", "jedi", "av"}
for _dist in importlib.metadata.distributions():
    _name = _dist.metadata["Name"]
    if _name and _name.lower() not in _SKIP_META:
        try:
            datas += copy_metadata(_name)
        except Exception:
            pass

hiddenimports = (
    collect_submodules("uvicorn")
    + collect_submodules("fastapi")
    + collect_submodules("starlette")
    + collect_submodules("websockets")
    + collect_submodules(
        "pymobiledevice3",
        filter=lambda name: (
            not name.startswith("pymobiledevice3.cli")
            and "vnc_server" not in name
            and "restore" not in name
        ),
    )
    + collect_submodules("srp", filter=lambda name: "test" not in name)
    + [
        "cryptography",
        "httpx",
        "httpcore",
        "certifi",
        "pydantic",
        "pydantic_core",
        "anyio",
        "anyio._backends._asyncio",
        "h11",
        "multipart",
        "python_multipart",
        "lzma",
        "_lzma",
        *(["compression.zstd"] if sys.version_info >= (3, 14) else ["backports.zstd"]),
        "pymobiledevice3.services.springboard",
        "pymobiledevice3.services.mobile_image_mounter",
    ]
)

binaries = []
for pkg in ("cryptography", "pytun_pmd3", "srp"):
    d, b, h = collect_all(pkg)
    datas += d
    binaries += b
    hiddenimports += [m for m in h if m != "srp.test_srp"]

a = Analysis(
    ["main.py"],
    pathex=[str(root)],
    binaries=binaries,
    datas=datas,
    hiddenimports=list(dict.fromkeys(hiddenimports)),
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[
        "tkinter",
        "matplotlib",
        "PIL.ImageTk",
        "av",
        "IPython",
        "jedi",
        "parso",
        "pytest",
        "srp.test_srp",
        "pymobiledevice3.cli",
        "pymobiledevice3.remote.core_device.vnc_server",
    ],
    noarchive=False,
)
pyz = PYZ(a.pure)
exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="signforge-engine",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=False,
    console=(sys.platform != "win32"),
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    name="signforge-engine",
)
