param(
    [switch]$BrowserOnly
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$TauriRelease = Join-Path $Root "src-tauri\target\release\signforge.exe"
$TauriDebug = Join-Path $Root "src-tauri\target\debug\signforge.exe"
$BackendDir = Join-Path $Root "backend"
$VenvPython = Join-Path $BackendDir ".venv\Scripts\python.exe"
$PortNum = 18420
if ($env:SIGNFORGE_PORT -match '^\d+$') {
    $parsedPort = [int]$env:SIGNFORGE_PORT
    if ($parsedPort -ge 1 -and $parsedPort -le 65535) {
        $PortNum = $parsedPort
    } else {
        Write-Warning "Ignoring out-of-range SIGNFORGE_PORT '$($env:SIGNFORGE_PORT)'; defaulting to 18420."
    }
}
$Port = [string]$PortNum
$BaseUrl = "http://127.0.0.1:$Port"

if (-not $BrowserOnly) {
    if (Test-Path $TauriRelease) {
        Write-Host "Launching native SignForge desktop app (release)..."
        Start-Process -FilePath $TauriRelease
        exit 0
    }
    if (Test-Path $TauriDebug) {
        Write-Host "Launching native SignForge desktop app..."
        Start-Process -FilePath $TauriDebug
        exit 0
    }
}

$FrontendIndex = Join-Path $Root "frontend\dist\index.html"
if (-not (Test-Path $FrontendIndex)) {
    Write-Warning "frontend/dist is not built yet. Run .\install.ps1 first to compile the web UI."
}

$AlreadyRunning = $false
try {
    $existing = Invoke-WebRequest -Uri "$BaseUrl/api/health" -TimeoutSec 2 -UseBasicParsing
    if ($existing.StatusCode -eq 200 -and $existing.Content -match "SignForge") {
        $AlreadyRunning = $true
    }
} catch {
    $AlreadyRunning = $false
}

if ($AlreadyRunning) {
    Write-Host "SignForge backend engine is already running on $BaseUrl."
    Start-Process $BaseUrl
    exit 0
}

Write-Host "Starting SignForge backend engine on $BaseUrl ..."
Push-Location $BackendDir
try {
    if (Test-Path $VenvPython) {
        Start-Process -FilePath $VenvPython -ArgumentList "-m","uvicorn","main:app","--host","127.0.0.1","--port",$Port -WorkingDirectory $BackendDir
    } elseif (Get-Command uv -ErrorAction SilentlyContinue) {
        Start-Process -FilePath "uv" -ArgumentList "run","uvicorn","main:app","--host","127.0.0.1","--port",$Port -WorkingDirectory $BackendDir
    } else {
        throw "Neither backend/.venv nor uv was found. Run .\install.ps1 first."
    }
} finally {
    Pop-Location
}

$Ready = $false
for ($i = 0; $i -lt 30; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri "$BaseUrl/api/health" -TimeoutSec 2 -UseBasicParsing
        if ($resp.StatusCode -eq 200 -and $resp.Content -match "SignForge") {
            $Ready = $true
            break
        }
    } catch {
        Start-Sleep -Milliseconds 500
    }
}

if (-not $Ready) {
    Write-Warning "Engine did not respond within 15 seconds on $BaseUrl; opening browser anyway."
}
Start-Process $BaseUrl
