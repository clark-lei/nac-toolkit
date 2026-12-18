param(
    [switch]$OneFile
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { $Py = "python" }

Set-Location $Root

$ModeFlag = if ($OneFile) { "--onefile" } else { "--onedir" }

# Optional app icon: only passed to PyInstaller when the asset exists.
$IconArgs = @()
$IconPath = Join-Path $Root "assets\app_icon.ico"
if (Test-Path $IconPath) {
    $IconArgs = @("--icon", $IconPath, "--add-data", "assets;assets")
}

& $Py -m PyInstaller `
    --noconfirm `
    --clean `
    --windowed `
    $ModeFlag `
    --name "NAC-Toolkit" `
    --add-data "components;components" `
    --add-data "esp32\prebuilt;esp32\prebuilt" `
    --collect-submodules esptool `
    --collect-data esptool `
    --hidden-import serial.tools.list_ports `
    $IconArgs `
    gui_main.py

if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "Build succeeded: $Root\dist\NAC-Toolkit"
