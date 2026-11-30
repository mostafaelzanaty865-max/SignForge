param(
    [switch]$BrowserOnly
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$TauriRelease = Join-Path $Root "src-tauri\target\release\signforge.exe"
$TauriDebug = Join-Path $Root "src-tauri\target\debug\signforge.exe"
$BackendDir = Join-Path $Root "backend"
$VenvPython = Join-Path $BackendDir ".venv\Scripts\python.exe"
$Port = if ($env:SIGNFORGE_PORT -match '^\d+$') { $env:SIGNFORGE_PORT } else { "18420" }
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

Write-Host "Starting SignForge backend engine on $BaseUrl ..."
Push-Location $BackendDir
try {
    if (Test-Path $VenvPython) {
        Start-Process -FilePath $VenvPython -ArgumentList "-m","uvicorn","main:app","--host","127.0.0.1","--port",$Port -WorkingDirectory $BackendDir
    } else {
        Start-Process -FilePath "uv" -ArgumentList "run","uvicorn","main:app","--host","127.0.0.1","--port",$Port -WorkingDirectory $BackendDir
    }
} finally {
    Pop-Location
}

$Ready = $false
for ($i = 0; $i -lt 30; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri "$BaseUrl/api/health" -TimeoutSec 2 -UseBasicParsing
        if ($resp.StatusCode -eq 200) {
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
