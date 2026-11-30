$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $FilePath @Arguments
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
    }
    if ($code -ne 0) {
        throw "Command failed ($code): $FilePath $($Arguments -join ' ')"
    }
}

Write-Host "=== SignForge Developer Setup (Windows) ===" -ForegroundColor Cyan

if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
    throw "Node.js (npm) not found. Install Node.js 20+ from https://nodejs.org and re-run .\install.ps1"
}

if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
    Write-Host "Installing uv (Python package manager)..." -ForegroundColor Yellow
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    powershell -ExecutionPolicy ByPass -c "irm https://astral.sh/uv/install.ps1 | iex"
    if ($LASTEXITCODE -ne 0) { throw "Failed to install uv" }
    $env:PATH = "$env:USERPROFILE\.local\bin;$env:PATH"
}

Write-Host "[1/3] Installing Python backend dependencies..." -ForegroundColor Cyan
Push-Location (Join-Path $Root "backend")
try {
    Invoke-Native -FilePath "uv" -Arguments @("sync")
} finally {
    Pop-Location
}

Write-Host "[2/3] Building frontend..." -ForegroundColor Cyan
Push-Location (Join-Path $Root "frontend")
try {
    Invoke-Native -FilePath "npm" -Arguments @("install", "--no-audit", "--no-fund")
    Invoke-Native -FilePath "npm" -Arguments @("run", "build")
} finally {
    Pop-Location
}

if (-not (Test-Path (Join-Path $Root "bin\bin\rcodesign.exe")) -and -not (Test-Path (Join-Path $Root "bin\rcodesign.exe"))) {
    if (Get-Command cargo -ErrorAction SilentlyContinue) {
        Write-Host "[3/3] Compiling native Rust signer (apple-codesign / rcodesign)..." -ForegroundColor Cyan
        Invoke-Native -FilePath "cargo" -Arguments @("install", "apple-codesign", "--version", "0.29.0", "--root", (Join-Path $Root "bin"))
    } else {
        Write-Host "[!] Rust cargo not found. Install Rust from https://rustup.rs or place rcodesign.exe in bin/." -ForegroundColor Yellow
    }
} else {
    Write-Host "[3/3] Native rcodesign.exe already present." -ForegroundColor Green
}

Write-Host "Setup complete! Launch SignForge via: .\start-signforge.ps1" -ForegroundColor Green
