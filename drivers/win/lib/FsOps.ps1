function Test-IsReparsePoint {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $false }
    return [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-ReparseTarget {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $null }
    if ($item.Target) {
        if ($item.Target -is [System.Array]) { return $item.Target[0] }
        return [string]$item.Target
    }
    return $null
}

function Test-DirectoryLocked {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    if (Test-IsReparsePoint $Path) { return $false }

    $parent = Split-Path -Parent $Path
    $leaf = Split-Path -Leaf $Path
    $probeName = "$leaf.__envscribe_probe__"
    $probePath = Join-Path $parent $probeName
    try {
        Rename-Item -LiteralPath $Path -NewName $probeName -ErrorAction Stop
        Rename-Item -LiteralPath $probePath -NewName $leaf -ErrorAction Stop
        return $false
    } catch {
        return $true
    }
}

function Get-LockHint {
    param([string]$Path, [string]$LinkName)
    $hints = @{
        "vscode"   = "Code"
        "lmstudio" = "LM Studio"
        "gimp"     = "gimp"
        "itunes"   = "iTunes"
        "apple"    = "iTunes"
        "bun"      = "bun"
        "deno"     = "deno"
    }
    $lower = ($Path + " " + $LinkName).ToLower()
    foreach ($k in $hints.Keys) {
        if ($lower -match $k) {
            $procName = $hints[$k]
            $running = Get-Process -Name "*$procName*" -ErrorAction SilentlyContinue
            if ($running) {
                $pName = $running[0].ProcessName
                return "Close '$pName' or run: Stop-Process -Name `"$pName`" -Force"
            }
        }
    }
    return "Close any application using '$Path' and retry."
}

function Move-DirectorySafe {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [switch]$DryRun
    )
    if ($DryRun) {
        Write-Host "  [DRY-RUN] robocopy `"$Source`" `"$Target`" /E /MOVE" -ForegroundColor DarkCyan
        return $true
    }
    if (-not (Test-Path -LiteralPath $Target)) {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
    }
    # Robocopy exit codes 0-7 indicate success (with/without copied files)
    $null = & robocopy $Source $Target /E /MOVE /R:1 /W:1 /NFL /NDL /NJH /NJS /NP
    $rc = $LASTEXITCODE
    if ($rc -ge 8) {
        Write-Host "  [ERROR] Robocopy failed with exit code $rc moving '$Source' -> '$Target'" -ForegroundColor Red
        return $false
    }
    if (Test-Path -LiteralPath $Source) {
        $remaining = Get-ChildItem -LiteralPath $Source -Force -ErrorAction SilentlyContinue
        if (-not $remaining) {
            Remove-Item -LiteralPath $Source -Force
        } else {
            Write-Host "  [WARN] Some files remained in '$Source'. Aborting link creation to prevent data loss." -ForegroundColor Yellow
            return $false
        }
    }
    return $true
}

function New-JunctionSafe {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target,
        [string]$LinkName = "",
        [switch]$DryRun
    )
    if (Test-IsReparsePoint $Source) {
        $currentTarget = Get-ReparseTarget $Source
        if ($currentTarget -and ((Normalize-PathString $currentTarget) -ieq (Normalize-PathString $Target))) {
            if (Test-Path -LiteralPath $Target) {
                return "ALREADY_OK"
            }
        }
        # Broken or mismatched reparse point: remove safely without touching target contents
        if ($DryRun) {
            Write-Host "  [DRY-RUN] Remove broken/old junction '$Source' and relink -> '$Target'" -ForegroundColor DarkCyan
            return "DRY_RUN"
        }
        [System.IO.Directory]::Delete($Source)
    } elseif (Test-Path -LiteralPath $Source) {
        if (Test-DirectoryLocked $Source) {
            $hint = Get-LockHint -Path $Source -LinkName $LinkName
            Write-Host "  [BLOCKED] '$Source' is locked by a running process." -ForegroundColor Red
            Write-Host "    -> Action: $hint" -ForegroundColor Yellow
            if ($LinkName) {
                Write-Host "    -> Retry:  envscribe apply -Only $LinkName" -ForegroundColor Yellow
            }
            return "LOCKED"
        }
        $moved = Move-DirectorySafe -Source $Source -Target $Target -DryRun:$DryRun
        if (-not $moved) { return "ERROR" }
    }

    if ($DryRun) {
        Write-Host "  [DRY-RUN] Create Junction: '$Source' -> '$Target'" -ForegroundColor DarkCyan
        return "DRY_RUN"
    }

    if (-not (Test-Path -LiteralPath $Target)) {
        New-Item -ItemType Directory -Path $Target -Force | Out-Null
    }
    $parent = Split-Path -Parent $Source
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    New-Item -ItemType Junction -Path $Source -Target $Target | Out-Null
    return "CREATED"
}