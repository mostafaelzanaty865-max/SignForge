param(
    [switch]$BrowserOnly
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$TauriRelease = Join-Path $Root "src-tauri\target\release\signforge.exe"
$TauriDebug = Join-Path $Root "src-tauri\target\debug\signforge.exe"
$BackendDir = Join-Path $Root "backend"
$VenvPython = Join-Path $BackendDir ".venv\Scripts\python.exe"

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

Write-Host "Starting SignForge backend engine on http://127.0.0.1:18420 ..."
Push-Location $BackendDir
try {
    if (Test-Path $VenvPython) {
        Start-Process -FilePath $VenvPython -ArgumentList "-m","uvicorn","main:app","--host","127.0.0.1","--port","18420" -WorkingDirectory $BackendDir
    } else {
        Start-Process -FilePath "uv" -ArgumentList "run","--no-sync","uvicorn","main:app","--host","127.0.0.1","--port","18420" -WorkingDirectory $BackendDir
    }
} finally {
    Pop-Location
}

Start-Sleep -Seconds 2
Start-Process "http://127.0.0.1:18420"
