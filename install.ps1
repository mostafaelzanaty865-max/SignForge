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

if (-not (Get-Command node -ErrorAction SilentlyContinue) -or -not (Get-Command npm -ErrorAction SilentlyContinue)) {
    throw "Node.js 20+ (node & npm) not found. Install Node.js 20+ from https://nodejs.org and re-run .\install.ps1"
}
$nodeVerRaw = (& node -v).Trim().TrimStart('v')
$nodeMajor = [int]($nodeVerRaw.Split('.')[0])
if ($nodeMajor -lt 20) {
    throw "Node.js $nodeVerRaw is too old. Install Node.js 20+ from https://nodejs.org and re-run .\install.ps1"
}

if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
    Write-Host "Installing uv (Python package manager)..." -ForegroundColor Yellow
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    powershell -ExecutionPolicy ByPass -c "irm https://astral.sh/uv/install.ps1 | iex"
    if ($LASTEXITCODE -ne 0) { throw "Failed to install uv" }
    $env:PATH = "$env:USERPROFILE\.local\bin;$env:PATH"
    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
        throw "uv installed, but not yet on PATH. Open a new PowerShell window and re-run .\install.ps1"
    }
}

Write-Host "[1/3] Installing Python backend dependencies..." -ForegroundColor Cyan
Push-Location (Join-Path $Root "backend")
try {
    Invoke-Native -FilePath "uv" -Arguments @("sync", "--dev")
} finally {
    Pop-Location
}

Write-Host "[2/3] Building frontend..." -ForegroundColor Cyan
Push-Location (Join-Path $Root "frontend")
try {
    if (Test-Path (Join-Path $Root "frontend\package-lock.json")) {
        try {
            Invoke-Native -FilePath "npm" -Arguments @("ci", "--no-audit", "--no-fund")
        } catch {
            Write-Warning "npm ci failed; falling back to npm install."
            Invoke-Native -FilePath "npm" -Arguments @("install", "--no-audit", "--no-fund")
        }
    } else {
        Invoke-Native -FilePath "npm" -Arguments @("install", "--no-audit", "--no-fund")
    }
    Invoke-Native -FilePath "npm" -Arguments @("run", "build")
} finally {
    Pop-Location
}

$RcodesignCandidates = @(
    (Join-Path $Root "bin\bin\rcodesign.exe"),
    (Join-Path $Root "bin\rcodesign.exe")
)
$RcodesignPath = $RcodesignCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $RcodesignPath) {
    if (Get-Command cargo -ErrorAction SilentlyContinue) {
        Write-Host "[3/3] Compiling native Rust signer (apple-codesign / rcodesign)..." -ForegroundColor Cyan
        Invoke-Native -FilePath "cargo" -Arguments @("install", "apple-codesign", "--version", "0.29.0", "--root", (Join-Path $Root "bin"))
        $RcodesignPath = $RcodesignCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    } else {
        throw "Rust cargo not found and bin/rcodesign.exe is missing. Install Rust (https://rustup.rs) + Visual Studio C++ Build Tools, or place rcodesign.exe in bin/."
    }
}
if (-not $RcodesignPath) {
    throw "rcodesign.exe was not found in bin/ after setup."
}
Invoke-Native -FilePath $RcodesignPath -Arguments @("--version")
Write-Host "[3/3] Native rcodesign.exe verified at $RcodesignPath" -ForegroundColor Green

Write-Host "Setup complete! Launch SignForge via: .\start-signforge.ps1" -ForegroundColor Green
