<#
.SYNOPSIS
Installs the envscribe global CLI shim and optionally binds ENVCFG_PATH.
.EXAMPLE
.\install.ps1 -BinDir "F:\Tools\bin" -ConfigPath "F:\Projects\my-env-config\manifest.json"
#>
[CmdletBinding()]
param(
    [Alias("BinPath")]
    [string]$BinDir = "$env:LOCALAPPDATA\envscribe\bin",

    [Alias("ManifestPath", "OutPath")]
    [string]$ConfigPath,

    [switch]$Help
)

$ErrorActionPreference = "Stop"
if ($Help) {
    Write-Host @"
Envscribe Installer

Usage:
  .\install.ps1 [-BinDir <path>] [-ConfigPath <manifest_path>] [-Help]

Parameters:
  -BinDir       Directory for envscribe.cmd shim (aliases: -BinPath).
                Default: `$env:LOCALAPPDATA\envscribe\bin
  -ConfigPath   Optional path to manifest.json to set ENVCFG_PATH (aliases: -ManifestPath, -OutPath).
"@
    exit 0
}
if (-not $PSBoundParameters.ContainsKey("BinDir")) {
    $inputBin = Read-Host "Enter install directory for envscribe.cmd [default: $BinDir]"
    if (-not [string]::IsNullOrWhiteSpace($inputBin)) { $BinDir = $inputBin.Trim() }
}
$EngineScript = Join-Path $PSScriptRoot "drivers\win\envscribe.ps1"

if (-not (Test-Path $EngineScript)) {
    Write-Error "Engine script not found at: $EngineScript"
    exit 1
}

if (-not (Test-Path $BinDir)) {
    New-Item -ItemType Directory -Path $BinDir -Force | Out-Null
    Write-Host "[DIR] Created: $BinDir" -ForegroundColor Green
}

$ShimPath = Join-Path $BinDir "envscribe.cmd"
$ShimContent = @"
@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$EngineScript" %*
"@
Set-Content -Path $ShimPath -Value $ShimContent -Encoding ASCII
Write-Host "[SHIM] Installed: $ShimPath -> $EngineScript" -ForegroundColor Green

# Idempotent User PATH update
$NormalizedBin = $BinDir.TrimEnd('\')
$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
$PathEntries = @()
if ($UserPath) {
    $PathEntries = $UserPath -split ";" | Where-Object { $_ -ne "" }
}
$ExistsInPath = $PathEntries | Where-Object { $_.TrimEnd('\') -ieq $NormalizedBin }

if (-not $ExistsInPath) {
    $NewPath = ($PathEntries + $NormalizedBin) -join ";"
    [Environment]::SetEnvironmentVariable("Path", $NewPath, "User")
    $env:Path = "$env:Path;$NormalizedBin"
    Write-Host "[PATH] Added to User PATH: $NormalizedBin" -ForegroundColor Green
} else {
    Write-Host "[PATH] Already in User PATH: $NormalizedBin" -ForegroundColor Cyan
}

if ($ConfigPath) {
    [Environment]::SetEnvironmentVariable("ENVCFG_PATH", $ConfigPath, "User")
    $env:ENVCFG_PATH = $ConfigPath
    Write-Host "[ENV] Set ENVCFG_PATH = $ConfigPath" -ForegroundColor Green
} else {
    $CurrentCfg = [Environment]::GetEnvironmentVariable("ENVCFG_PATH", "User")
    if ($CurrentCfg) {
        Write-Host "[ENV] Existing ENVCFG_PATH kept: $CurrentCfg" -ForegroundColor Cyan
    } else {
        Write-Host "[INFO] ENVCFG_PATH is not set yet. You can specify it later or during 'envscribe init'." -ForegroundColor Yellow
    }
}

Write-Host "`n[DONE] Envscribe installed. Open a new terminal or run 'envscribe help' after Iteration 2." -ForegroundColor Yellow