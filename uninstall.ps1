[CmdletBinding()]
param(
    [Alias("BinPath")]
    [string]$BinDir = "$env:LOCALAPPDATA\envscribe\bin",
    [switch]$RemoveFromPath
)

$ErrorActionPreference = "Stop"
if (-not $PSBoundParameters.ContainsKey("BinDir")) {
    $detectedCmd = Get-Command "envscribe.cmd" -ErrorAction SilentlyContinue
    $suggested = if ($detectedCmd) { Split-Path -Parent $detectedCmd.Source } else { $BinDir }
    $inputBin = Read-Host "Enter directory where envscribe.cmd is installed [default: $suggested]"
    $BinDir = if ([string]::IsNullOrWhiteSpace($inputBin)) { $suggested } else { $inputBin.Trim() }
}
$ShimPath = Join-Path $BinDir "envscribe.cmd"

if (Test-Path $ShimPath) {
    Remove-Item -Path $ShimPath -Force
    Write-Host "[SHIM] Removed: $ShimPath" -ForegroundColor Green
} else {
    Write-Host "[SHIM] Not found: $ShimPath" -ForegroundColor Cyan
}

$CurrentCfg = [Environment]::GetEnvironmentVariable("ENVCFG_PATH", "User")
if ($CurrentCfg) {
    [Environment]::SetEnvironmentVariable("ENVCFG_PATH", $null, "User")
    Remove-Item Env:\ENVCFG_PATH -ErrorAction SilentlyContinue
    Write-Host "[ENV] Removed ENVCFG_PATH (your manifest file at '$CurrentCfg' was NOT touched)." -ForegroundColor Green
}

$NormalizedBin = $BinDir.TrimEnd('\')
$BinIsEmpty = (Test-Path $BinDir) -and ((Get-ChildItem -Path $BinDir -Force | Measure-Object).Count -eq 0)

if ($RemoveFromPath -or $BinIsEmpty) {
    $UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($UserPath) {
        $NewEntries = ($UserPath -split ";") | Where-Object { $_ -ne "" -and ($_.TrimEnd('\') -ine $NormalizedBin) }
        [Environment]::SetEnvironmentVariable("Path", ($NewEntries -join ";"), "User")
        Write-Host "[PATH] Removed from User PATH: $NormalizedBin" -ForegroundColor Green
    }
} else {
    Write-Host "[PATH] Kept $BinDir in User PATH (directory is not empty; pass -RemoveFromPath to force)." -ForegroundColor Yellow
}

if ($BinIsEmpty -and (Test-Path $BinDir)) {
    Remove-Item -Path $BinDir -Force -ErrorAction SilentlyContinue
    $parentDir = Split-Path -Parent $BinDir
    if ((Split-Path -Leaf $parentDir) -ieq "envscribe" -and ((Get-ChildItem -Path $parentDir -Force | Measure-Object).Count -eq 0)) {
        Remove-Item -Path $parentDir -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "`n[DONE] Envscribe uninstalled cleanly." -ForegroundColor Yellow