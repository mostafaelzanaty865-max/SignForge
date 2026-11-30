param(
    [string]$Version = "1.0.0"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$FrontendDir = Join-Path $Root "frontend"
$BackendDir = Join-Path $Root "backend"
$TauriDir = Join-Path $Root "src-tauri"
$ReleaseRoot = Join-Path $Root "release"
$BundleDir = Join-Path $ReleaseRoot "SignForge-Windows-x64"
$ZipOut = Join-Path $ReleaseRoot "SignForge-v$Version-Windows-x64-Portable.zip"

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$AllowFailure
    )
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $FilePath @Arguments | Out-Host
        $code = [int]$LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
    }
    if (-not $AllowFailure -and $code -ne 0) {
        throw "Command failed ($code): $FilePath $($Arguments -join ' ')"
    }
    return $code
}

Write-Host "[1/4] Building React + TypeScript frontend..." -ForegroundColor Cyan
Push-Location $FrontendDir
try {
    $ciCode = Invoke-Native -FilePath "npm" -Arguments @("ci", "--no-audit", "--no-fund") -AllowFailure
    if ($ciCode -ne 0) {
        Invoke-Native -FilePath "npm" -Arguments @("install", "--no-audit", "--no-fund") | Out-Null
    }
    Invoke-Native -FilePath "npm" -Arguments @("run", "build") | Out-Null
} finally {
    Pop-Location
}

Write-Host "[2/4] Bundling standalone Python engine with PyInstaller..." -ForegroundColor Cyan
Push-Location $BackendDir
try {
    Invoke-Native -FilePath "uv" -Arguments @("run", "pyinstaller", "--clean", "--noconfirm", "signforge_engine.spec") | Out-Null
} finally {
    Pop-Location
}

Write-Host "[3/4] Building native Tauri v2 desktop binary (release)..." -ForegroundColor Cyan
Push-Location $TauriDir
try {
    Invoke-Native -FilePath "cargo" -Arguments @("build", "--release") | Out-Null
} finally {
    Pop-Location
}

Write-Host "[4/4] Assembling portable Windows x64 release..." -ForegroundColor Cyan
if (Test-Path $BundleDir) { Remove-Item -Recurse -Force $BundleDir }
New-Item -ItemType Directory -Path $BundleDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $BundleDir "bin") -Force | Out-Null

Copy-Item (Join-Path $TauriDir "target\release\signforge.exe") (Join-Path $BundleDir "signforge.exe")
Copy-Item -Recurse (Join-Path $BackendDir "dist\signforge-engine") (Join-Path $BundleDir "engine")
if (Test-Path (Join-Path $Root "LICENSE")) {
    Copy-Item (Join-Path $Root "LICENSE") (Join-Path $BundleDir "LICENSE")
}
if (Test-Path (Join-Path $Root "README.md")) {
    Copy-Item (Join-Path $Root "README.md") (Join-Path $BundleDir "README.md")
}

$RcodesignCandidates = @(
    (Join-Path $Root "bin\bin\rcodesign.exe"),
    (Join-Path $Root "bin\rcodesign.exe")
)
$Rcodesign = $RcodesignCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $Rcodesign) {
    throw "rcodesign.exe not found in bin/. Install via: cargo install apple-codesign --root bin"
}
Copy-Item $Rcodesign (Join-Path $BundleDir "bin\rcodesign.exe")

# Bundle MSVC runtime DLLs beside rcodesign.exe so clean Windows 10/11 PCs without VC++ Redist can sign!
foreach ($dllName in @("VCRUNTIME140.dll", "VCRUNTIME140_1.dll")) {
    $dllSrc = Join-Path $BundleDir "engine\_internal\$dllName"
    if (Test-Path $dllSrc) {
        Copy-Item $dllSrc (Join-Path $BundleDir "bin\$dllName") -Force
    }
}

if (Test-Path $ZipOut) { Remove-Item -Force $ZipOut }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $BundleDir,
    $ZipOut,
    [System.IO.Compression.CompressionLevel]::Optimal,
    $false
)

Write-Host "Release ready: $ZipOut" -ForegroundColor Green
