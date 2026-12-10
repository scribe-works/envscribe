function Get-ManifestPath {
    param([string]$ExplicitPath)
    if ($ExplicitPath) { return $ExplicitPath }
    if ($env:ENVCFG_PATH) { return $env:ENVCFG_PATH }
    $userVal = [Environment]::GetEnvironmentVariable("ENVCFG_PATH", "User")
    if ($userVal) { return $userVal }
    return $null
}

function Resolve-ManifestPath {
    param([string]$ExplicitPath)
    $mp = Get-ManifestPath -ExplicitPath $ExplicitPath
    if ($mp) { return $mp }

    $defaultPath = Join-Path $env:USERPROFILE ".config\envscribe\manifest.json"
    $inputPath = Read-Host "ENVCFG_PATH is not set. Enter path to manifest.json [default: $defaultPath]"
    $mp = if ([string]::IsNullOrWhiteSpace($inputPath)) { $defaultPath } else { $inputPath.Trim() }
    if (Test-Path -LiteralPath $mp) {
        [Environment]::SetEnvironmentVariable("ENVCFG_PATH", $mp, "User")
        $env:ENVCFG_PATH = $mp
        Write-Host "[ENV] Set ENVCFG_PATH = $mp" -ForegroundColor Green
    }
    return $mp
}

function Normalize-PathString {
    param([string]$PathStr)
    if ([string]::IsNullOrWhiteSpace($PathStr)) { return $PathStr }
    $p = $PathStr.Trim()
    $isUnc = $p.StartsWith("\\")
    $body = if ($isUnc) { $p.Substring(2) } else { $p }
    $body = $body -replace '\\{2,}', '\'
    $res = if ($isUnc) { "\\" + $body } else { $body }
    return $res.TrimEnd('\')
}

function Expand-EnvPath {
    param(
        [string]$PathStr,
        $Volumes = $null
    )
    if (-not $PathStr) { return $PathStr }
    $p = $PathStr
    if ($Volumes) {
        if ($Volumes.dev_drive) {
            $dd = $Volumes.dev_drive.TrimEnd('\')
            $p = $p -replace '%DEVDRIVE%', $dd
        }
        if ($Volumes.vault) {
            $vl = $Volumes.vault.TrimEnd('\')
            $p = $p -replace '%VAULT%', $vl
        }
    }
    return [Environment]::ExpandEnvironmentVariables($p)
}

function Contract-EnvPath {
    param(
        [string]$PathStr,
        $Volumes = $null
    )
    if (-not $PathStr) { return $PathStr }
    $p = $PathStr
    # Order matters: check deeper AppData folders before USERPROFILE
    $replacements = @(
        @{ Env = "%LOCALAPPDATA%"; Val = $env:LOCALAPPDATA },
        @{ Env = "%APPDATA%";      Val = $env:APPDATA },
        @{ Env = "%USERPROFILE%";  Val = $env:USERPROFILE }
    )
    foreach ($r in $replacements) {
        if ($r.Val -and $p.StartsWith($r.Val, [System.StringComparison]::OrdinalIgnoreCase)) {
            $rest = $p.Substring($r.Val.Length)
            if ($rest -eq "" -or $rest.StartsWith("\")) {
                return $r.Env + $rest
            }
        }
    }
    if ($Volumes) {
        $volMap = @()
        if ($Volumes.dev_drive) { $volMap += @{ Env = "%DEVDRIVE%"; Val = $Volumes.dev_drive.TrimEnd('\') } }
        if ($Volumes.vault)     { $volMap += @{ Env = "%VAULT%";    Val = $Volumes.vault.TrimEnd('\') } }
        foreach ($v in $volMap) {
            if ($v.Val -and $p.StartsWith($v.Val, [System.StringComparison]::OrdinalIgnoreCase)) {
                $rest = $p.Substring($v.Val.Length)
                if ($rest -eq "" -or $rest.StartsWith("\")) {
                    return $v.Env + $rest
                }
            }
        }
    }
    return $p
}

function Load-Manifest {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        throw "Manifest not found: '$Path'. Set ENVCFG_PATH or run 'envscribe init'."
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $data = $raw | ConvertFrom-Json

    # Normalize arrays for PS 5.1 safety
    if (-not $data.base_directories) { $data | Add-Member -NotePropertyName "base_directories" -NotePropertyValue @() -Force }
    if (-not $data.path_entries) { $data | Add-Member -NotePropertyName "path_entries" -NotePropertyValue @() -Force }
    if (-not $data.links) { $data | Add-Member -NotePropertyName "links" -NotePropertyValue @() -Force }
    if (-not $data.env_vars) { $data | Add-Member -NotePropertyName "env_vars" -NotePropertyValue ([PSCustomObject]@{}) -Force }
    if (-not $data.cleanup) {
        $data | Add-Member -NotePropertyName "cleanup" -NotePropertyValue ([PSCustomObject]@{ wipe_targets = @(); commands = @() }) -Force
    }
    if (-not $data.audit) {
        $data | Add-Member -NotePropertyName "audit" -NotePropertyValue ([PSCustomObject]@{ ignore_paths = @() }) -Force
    }
    if (-not $data.audit.ignore_paths) {
        $data.audit | Add-Member -NotePropertyName "ignore_paths" -NotePropertyValue @() -Force
    }
    $data.base_directories = @($data.base_directories)
    $data.path_entries = @($data.path_entries)
    $data.links = @($data.links)
    $data.cleanup.wipe_targets = @($data.cleanup.wipe_targets)
    $data.cleanup.commands = @($data.cleanup.commands)
    $data.audit.ignore_paths = @($data.audit.ignore_paths)
    return $data
}

function Save-Manifest {
    param(
        [Parameter(Mandatory)]$Data,
        [Parameter(Mandatory)][string]$Path
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Data | ConvertTo-Json -Depth 10
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $json, $utf8NoBom)
    Write-Host "[MANIFEST] Saved: $Path" -ForegroundColor Cyan
}

function Backup-EnvironmentState {
    param([Parameter(Mandatory)][string]$ManifestPath)
    $manifestDir = Split-Path -Parent $ManifestPath
    $backupDir = Join-Path $manifestDir ".envscribe"
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupFile = Join-Path $backupDir "backup-$stamp.json"

    $userVars = [Environment]::GetEnvironmentVariables("User")
    $varsObj = [ordered]@{}
    foreach ($k in ($userVars.Keys | Sort-Object)) {
        $varsObj[$k] = $userVars[$k]
    }
    $payload = [ordered]@{
        timestamp = (Get-Date).ToString("o")
        env_vars  = $varsObj
    }
    $json = $payload | ConvertTo-Json -Depth 5
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($backupFile, $json, $utf8NoBom)
    Write-Host "[BACKUP] User environment snapshot saved: $backupFile" -ForegroundColor DarkGray

    if (Test-Path -LiteralPath $ManifestPath) {
        $manifestBackupFile = Join-Path $backupDir "manifest-$stamp.json"
        [System.IO.File]::Copy($ManifestPath, $manifestBackupFile, $true)
        Write-Host "[BACKUP] Manifest snapshot saved: $manifestBackupFile" -ForegroundColor DarkGray
    }
}

function Test-IsSubPath {
    param(
        [string]$Parent,
        [string]$Child
    )
    if ([string]::IsNullOrWhiteSpace($Parent) -or [string]::IsNullOrWhiteSpace($Child)) { return $false }
    $normParent = Normalize-PathString $Parent
    $normChild = Normalize-PathString $Child
    return $normChild.StartsWith("$normParent\", [System.StringComparison]::OrdinalIgnoreCase)
}

function Resolve-BatchInput {
    param([string[]]$InputItems, [string]$FallbackValue = "")
    $raw = if ($InputItems -and $InputItems.Count -gt 0) { @($InputItems) } elseif ($FallbackValue) { @($FallbackValue) } else { @() }
    return @($raw | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}