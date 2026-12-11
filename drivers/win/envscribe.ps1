[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet("init", "audit", "sync", "apply", "clean", "add", "set-link", "add-env", "remove-env", "add-path", "remove-path", "add-ignore", "remove-ignore", "add-clean", "remove-clean", "remove", "help")]
    [string]$Command = "help",

    [string]$Name,
    [ValidateSet("cache", "tool", "vault", "unknown")]
    [string]$Type = "cache",
    [string]$Source,
    [string]$Target,
    [string]$Value,
    [string[]]$Path,
    [string]$Only,
    [Alias("ManifestPath", "ConfigPath")]
    [string]$OutPath,
    [string]$Scaffold,
    [switch]$SafeToWipe,
    [switch]$NoSafeToWipe,
    [switch]$Restore,
    [switch]$DryRun,
    [switch]$NoMigrate,
    [switch]$Prune,
    [switch]$ShowIgnored,
    [switch]$List,
    [switch]$Yes,
    [switch]$Force,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
if ($Help) { $Command = "help" }
$LibDir = Join-Path $PSScriptRoot "lib"
. (Join-Path $LibDir "Manifest.ps1")
. (Join-Path $LibDir "FsOps.ps1")
. (Join-Path $LibDir "Discovery.ps1")
. (Join-Path $LibDir "Audit.ps1")

function Invoke-ApplyLink {
    param($Link, $Volumes = $null, [switch]$DryRun)
    $src = Expand-EnvPath $Link.source -Volumes $Volumes
    $dst = Expand-EnvPath $Link.target -Volumes $Volumes
    $res = New-JunctionSafe -Source $src -Target $dst -LinkName $Link.name -DryRun:$DryRun
    if ($res -eq "CREATED") {
        Write-Host "  [LINK] Applied ($($Link.name)): $src -> $dst" -ForegroundColor Green
    } elseif ($res -eq "ALREADY_OK") {
        Write-Host "  [OK] $($Link.name)" -ForegroundColor DarkGray
    }
}

switch ($Command) {
    "init" {
        Invoke-EnvscribeInit -OutPath $OutPath -ScaffoldDrive $Scaffold -Force:$Force
    }

    "audit" {
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        Invoke-EnvscribeAudit -ManifestPath $mp -ShowIgnored:$ShowIgnored
    }

    "sync" {
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        Invoke-EnvscribeSync -ManifestPath $mp -Prune:$Prune -DryRun:$DryRun
    }

    "apply" {
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        Write-Host "=== ENVSCRIBE APPLY ===" -ForegroundColor Yellow

        if (-not $DryRun) {
            Backup-EnvironmentState -ManifestPath $mp
        }

        if (-not $Only) {
            foreach ($dir in $m.base_directories) {
                $expDir = Expand-EnvPath $dir -Volumes $m.volumes
                if (-not (Test-Path -LiteralPath $expDir)) {
                    if ($DryRun) { Write-Host "  [DRY-RUN] Create dir: $expDir" -ForegroundColor DarkCyan }
                    else {
                        New-Item -ItemType Directory -Path $expDir -Force | Out-Null
                        Write-Host "  [DIR] Created: $expDir" -ForegroundColor Green
                    }
                }
            }

            foreach ($prop in $m.env_vars.PSObject.Properties) {
                $cur = [Environment]::GetEnvironmentVariable($prop.Name, "User")
                $expVal = Expand-EnvPath $prop.Value -Volumes $m.volumes
                $normCur = if ($cur -and $cur -match "^[A-Za-z]:\\") { Normalize-PathString $cur } else { $cur }
                $normExp = if ($expVal -and $expVal -match "^[A-Za-z]:\\") { Normalize-PathString $expVal } else { $expVal }
                if ($normCur -ne $normExp) {
                    if ($DryRun) { Write-Host "  [DRY-RUN] Set Env $($prop.Name) = $expVal" -ForegroundColor DarkCyan }
                    else {
                        [Environment]::SetEnvironmentVariable($prop.Name, $expVal, "User")
                        Write-Host "  [ENV] Set: $($prop.Name) = $expVal" -ForegroundColor Green
                    }
                }
            }

            $rawPath = [Environment]::GetEnvironmentVariable("Path", "User")
            $pathList = @()
            if ($rawPath) { $pathList = $rawPath -split ";" | Where-Object { $_ -ne "" } }
            $normList = $pathList | ForEach-Object { (Normalize-PathString $_).ToLower() }
            $updated = $false
            foreach ($p in $m.path_entries) {
                $expP = Expand-EnvPath $p -Volumes $m.volumes
                $normP = (Normalize-PathString $expP).ToLower()
                if ($normList -notcontains $normP) {
                    if ($DryRun) { Write-Host "  [DRY-RUN] Add to PATH: $expP" -ForegroundColor DarkCyan }
                    else {
                        $pathList += $expP
                        $normList += $normP
                        $updated = $true
                        Write-Host "  [PATH] Added: $expP" -ForegroundColor Green
                    }
                }
            }
            if ($updated -and -not $DryRun) {
                [Environment]::SetEnvironmentVariable("Path", ($pathList -join ";"), "User")
            }
        }

        $linksToProcess = if ($Only) { @($m.links | Where-Object { $_.name -eq $Only }) } else { $m.links }
        if ($Only -and $linksToProcess.Count -eq 0) {
            Write-Error "Link '$Only' not found in manifest."
            exit 1
        }
        foreach ($link in $linksToProcess) {
            Invoke-ApplyLink -Link $link -Volumes $m.volumes -DryRun:$DryRun
        }
    }

    "clean" {
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        Write-Host "=== ENVSCRIBE CLEAN ===" -ForegroundColor Yellow

        $targets = @()
        $seenDirs = @{}

        foreach ($l in $m.links) {
            if ($l.safe_to_wipe -eq $true) {
                $dir = Normalize-PathString (Expand-EnvPath $l.target -Volumes $m.volumes)
                if ($dir -and -not $seenDirs.ContainsKey($dir.ToLower())) {
                    $seenDirs[$dir.ToLower()] = $true
                    $targets += [PSCustomObject]@{ Label = $l.name; Dir = $dir }
                }
            }
        }
        foreach ($wt in $m.cleanup.wipe_targets) {
            $dir = (Expand-EnvPath $wt -Volumes $m.volumes) -replace '\\\*$', ''
            $dir = Normalize-PathString $dir
            if ($dir -and -not $seenDirs.ContainsKey($dir.ToLower())) {
                $seenDirs[$dir.ToLower()] = $true
                $targets += [PSCustomObject]@{ Label = "wipe_target"; Dir = $dir }
            }
        }

        $nonEmpty = @()
        [long]$totalBytes = 0
        foreach ($t in $targets) {
            if (Test-Path -LiteralPath $t.Dir -PathType Container) {
                $sum = (Get-ChildItem -LiteralPath $t.Dir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                if ($sum -gt 0) {
                    $totalBytes += $sum
                    $sizeStr = if ($sum -ge 1GB) { "$([math]::Round($sum / 1GB, 2)) GB" } else { "$([math]::Round($sum / 1MB, 1)) MB" }
                    $nonEmpty += [PSCustomObject]@{ Label = $t.Label; Dir = $t.Dir; SizeStr = $sizeStr; Bytes = $sum }
                }
            }
        }

        if ($nonEmpty.Count -eq 0 -and $m.cleanup.commands.Count -eq 0) {
            Write-Host "  [OK] Nothing to clean." -ForegroundColor Green
            break
        }

        foreach ($item in ($nonEmpty | Sort-Object -Property Bytes -Descending)) {
            Write-Host "  [CACHE] $($item.SizeStr.PadLeft(9)) : $($item.Label) ($($item.Dir))" -ForegroundColor DarkYellow
        }
        $totalStr = if ($totalBytes -ge 1GB) { "$([math]::Round($totalBytes / 1GB, 2)) GB" } else { "$([math]::Round($totalBytes / 1MB, 1)) MB" }
        Write-Host "`nTotal reclaimable: $totalStr" -ForegroundColor Cyan
        foreach ($cmd in $m.cleanup.commands) {
            Write-Host "  [CMD] $cmd" -ForegroundColor DarkYellow
        }

        if ($DryRun) {
            Write-Host "[DRY-RUN] No files were deleted and no commands executed." -ForegroundColor DarkCyan
            break
        }

        if (($nonEmpty.Count -gt 0 -or $m.cleanup.commands.Count -gt 0) -and -not $Yes) {
            $ans = Read-Host "Proceed with cleanup? [y/N]"
            if ($ans -notin @("y", "Y", "yes", "YES")) {
                Write-Host "[ABORTED] Cleanup cancelled." -ForegroundColor Yellow
                break
            }
        }

        foreach ($item in $nonEmpty) {
            Get-ChildItem -LiteralPath $item.Dir -Force -ErrorAction SilentlyContinue | ForEach-Object {
                if (Test-IsReparsePoint $_.FullName) {
                    [System.IO.Directory]::Delete($_.FullName)
                } else {
                    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            Write-Host "  [CLEANED] $($item.Label) ($($item.Dir))" -ForegroundColor Green
        }
        foreach ($cmd in $m.cleanup.commands) {
            Write-Host "  [EXEC] $cmd" -ForegroundColor Cyan
            Invoke-Expression $cmd
        }
    }

    "add" {
        if (-not $Name -or -not $Source -or -not $Target) {
            Write-Error "Usage: envscribe add -Name <id> -Type <cache|tool|vault> -Source <path> -Target <path> [-SafeToWipe] [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        if ($m.links | Where-Object { $_.name -eq $Name }) {
            Write-Error "Link '$Name' already exists in manifest."
            exit 1
        }
        $newLink = [PSCustomObject]@{
            name         = $Name
            category     = $Type
            source       = Contract-EnvPath (Normalize-PathString $Source) -Volumes $m.volumes
            target       = Contract-EnvPath (Normalize-PathString $Target) -Volumes $m.volumes
            safe_to_wipe = [bool]$SafeToWipe
            status       = "active"
        }
        if (-not $DryRun) {
            Backup-EnvironmentState -ManifestPath $mp
            $m.links += $newLink
            Save-Manifest -Data $m -Path $mp
        } else {
            Write-Host "  [DRY-RUN] Would register link '$Name' in manifest." -ForegroundColor DarkCyan
        }
        Invoke-ApplyLink -Link $newLink -Volumes $m.volumes -DryRun:$DryRun
    }

    "add-env" {
        if (-not $Name -or -not $Value) {
            Write-Error "Usage: envscribe add-env -Name <VAR_NAME> -Value <VALUE> [-NoMigrate] [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp

        $expandedVal = Expand-EnvPath $Value -Volumes $m.volumes
        $normVal = if ($expandedVal -match "^[A-Za-z]:\\") { Normalize-PathString $expandedVal } else { $expandedVal }
        $manifestVal = if ($normVal -match "^[A-Za-z]:\\") { Contract-EnvPath $normVal -Volumes $m.volumes } else { $normVal }

        $oldVal = [Environment]::GetEnvironmentVariable($Name, "User")
        if (-not $oldVal -and $m.env_vars.PSObject.Properties[$Name]) {
            $oldVal = Expand-EnvPath ([string]$m.env_vars.PSObject.Properties[$Name].Value) -Volumes $m.volumes
        }

        if (-not $NoMigrate -and $oldVal -and ((Normalize-PathString $oldVal) -ine $normVal) -and ($oldVal.Length -gt 3) -and (Test-Path -LiteralPath $oldVal -PathType Container)) {
            $normOld = Normalize-PathString $oldVal
            $isBaseDir = @($m.base_directories | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() }) -contains $normOld.ToLower()
            if ($isBaseDir -or (Test-IsSubPath -Parent $normOld -Child $normVal)) {
                Write-Host "  [BLOCKED] Refusing to migrate '$normOld' into '$normVal' (base directory or nested target)." -ForegroundColor Red
                Write-Host "    -> Action: Re-run with -NoMigrate or move files manually." -ForegroundColor Yellow
                exit 1
            }
            if (Test-DirectoryLocked $oldVal) {
                $hint = Get-LockHint -Path $oldVal -LinkName $Name
                Write-Host "  [BLOCKED] '$oldVal' is locked by a running process." -ForegroundColor Red
                Write-Host "    -> Action: $hint" -ForegroundColor Yellow
                exit 1
            }
            Write-Host "  [MIGRATE] Moving directory '$oldVal' -> '$normVal'..." -ForegroundColor Cyan
            $moved = Move-DirectorySafe -Source $oldVal -Target $normVal -DryRun:$DryRun
            if (-not $moved) { exit 1 }
        }

        $hasWipeFlag = $PSBoundParameters.ContainsKey("SafeToWipe") -or $PSBoundParameters.ContainsKey("NoSafeToWipe")
        $wipeVal = if ($PSBoundParameters.ContainsKey("NoSafeToWipe")) { $false } else { [bool]$SafeToWipe }
        $wipeTargetEntry = "$manifestVal\*"

        if ($DryRun) {
            Write-Host "  [DRY-RUN] Would set User Env '$Name' = '$normVal' (manifest: '$manifestVal')." -ForegroundColor DarkCyan
            if ($hasWipeFlag -and ($normVal -match "^[A-Za-z]:\\")) {
                if ($wipeVal) { Write-Host "  [DRY-RUN] Would add '$wipeTargetEntry' to cleanup.wipe_targets." -ForegroundColor DarkCyan }
                else { Write-Host "  [DRY-RUN] Would remove '$wipeTargetEntry' from cleanup.wipe_targets (if present)." -ForegroundColor DarkCyan }
            }
        } else {
            Backup-EnvironmentState -ManifestPath $mp
            $m.env_vars | Add-Member -NotePropertyName $Name -NotePropertyValue $manifestVal -Force
            if ($hasWipeFlag) {
                if ($normVal -notmatch "^[A-Za-z]:\\") {
                    Write-Host "  [WARN] -SafeToWipe ignored because '$Name' value is not a directory path." -ForegroundColor DarkYellow
                } elseif ($wipeVal) {
                    $existsWt = @($m.cleanup.wipe_targets | Where-Object {
                        (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower() -eq $normVal.ToLower()
                    }).Count -gt 0
                    if (-not $existsWt) {
                        $m.cleanup.wipe_targets += $wipeTargetEntry
                        Write-Host "  [CLEANUP] Added to wipe_targets: $wipeTargetEntry" -ForegroundColor Green
                    }
                } else {
                    $filteredWt = @($m.cleanup.wipe_targets | Where-Object {
                        (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower() -ne $normVal.ToLower()
                    })
                    if ($filteredWt.Count -lt $m.cleanup.wipe_targets.Count) {
                        $m.cleanup.wipe_targets = $filteredWt
                        Write-Host "  [CLEANUP] Removed from wipe_targets: $wipeTargetEntry" -ForegroundColor DarkYellow
                    }
                }
            }
            Save-Manifest -Data $m -Path $mp
            [Environment]::SetEnvironmentVariable($Name, $normVal, "User")
            Write-Host "  [ENV] Set: $Name = $normVal" -ForegroundColor Green
        }
    }

    "remove-env" {
        if (-not $Name) {
            Write-Error "Usage: envscribe remove-env -Name <VAR_NAME> [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp

        $inManifest = [bool]$m.env_vars.PSObject.Properties[$Name]
        $inSys = [bool][Environment]::GetEnvironmentVariable($Name, "User")

        if (-not $inManifest -and -not $inSys) {
            Write-Host "  [OK] '$Name' not found in manifest or User EnvVars." -ForegroundColor DarkGray
        } elseif ($DryRun) {
            if ($inManifest) { Write-Host "  [DRY-RUN] Would remove '$Name' from manifest env_vars." -ForegroundColor DarkCyan }
            if ($inSys) { Write-Host "  [DRY-RUN] Would remove '$Name' from User EnvVars." -ForegroundColor DarkCyan }
        } else {
            Backup-EnvironmentState -ManifestPath $mp
            if ($inManifest) {
                $oldManifestVal = [string]$m.env_vars.PSObject.Properties[$Name].Value
                $m.env_vars.PSObject.Properties.Remove($Name)
                $expOld = Expand-EnvPath $oldManifestVal -Volumes $m.volumes
                if ($expOld -match "^[A-Za-z]:\\" -and $m.cleanup.wipe_targets.Count -gt 0) {
                    $normOld = (Normalize-PathString $expOld).ToLower()
                    $m.cleanup.wipe_targets = @($m.cleanup.wipe_targets | Where-Object {
                        (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower() -ne $normOld
                    })
                }
                Save-Manifest -Data $m -Path $mp
                Write-Host "  [MANIFEST] Removed from env_vars: $Name" -ForegroundColor Green
            }
            if ($inSys) {
                [Environment]::SetEnvironmentVariable($Name, $null, "User")
                Remove-Item "Env:\$Name" -ErrorAction SilentlyContinue
                Write-Host "  [ENV] Removed from User EnvVars: $Name" -ForegroundColor Green
            }
        }
    }

    "add-path" {
        $items = Resolve-BatchInput -InputItems $Path -FallbackValue $Value
        if ($items.Count -eq 0) {
            Write-Error "Usage: envscribe add-path -Path <DIR1>,<DIR2>,... [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $manifestNorm = @($m.path_entries | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
        $rawPath = [Environment]::GetEnvironmentVariable("Path", "User")
        $sysList = if ($rawPath) { @($rawPath -split ";" | Where-Object { $_ -ne "" }) } else { @() }
        $sysNorm = @($sysList | ForEach-Object { (Normalize-PathString $_).ToLower() })
        $manifestChanged = $false
        $sysChanged = $false

        foreach ($p in $items) {
            $expP = Normalize-PathString (Expand-EnvPath $p -Volumes $m.volumes)
            $normP = $expP.ToLower()
            $manifestP = Contract-EnvPath $expP -Volumes $m.volumes
            $inManifest = $manifestNorm -contains $normP
            $inSys = $sysNorm -contains $normP

            if ($inManifest -and $inSys) {
                Write-Host "  [OK] '$expP' is already in manifest and User PATH." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                if (-not $inManifest) { Write-Host "  [DRY-RUN] Would add '$manifestP' to manifest path_entries." -ForegroundColor DarkCyan }
                if (-not $inSys) { Write-Host "  [DRY-RUN] Would add '$expP' to User PATH." -ForegroundColor DarkCyan }
            } else {
                if (-not $manifestChanged -and -not $sysChanged) { Backup-EnvironmentState -ManifestPath $mp }
                if (-not $inManifest) {
                    $m.path_entries += $manifestP
                    $manifestNorm += $normP
                    $manifestChanged = $true
                    Write-Host "  [MANIFEST] Added to path_entries: $manifestP" -ForegroundColor Green
                }
                if (-not $inSys) {
                    $sysList += $expP
                    $sysNorm += $normP
                    $sysChanged = $true
                    Write-Host "  [PATH] Added to User PATH: $expP" -ForegroundColor Green
                }
            }
        }
        if ($manifestChanged -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($sysChanged -and -not $DryRun) { [Environment]::SetEnvironmentVariable("Path", ($sysList -join ";"), "User") }
    }

    "remove-path" {
        $items = Resolve-BatchInput -InputItems $Path -FallbackValue $Value
        if ($items.Count -eq 0) {
            Write-Error "Usage: envscribe remove-path -Path <DIR1>,<DIR2>,... [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $manifestNorm = @($m.path_entries | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
        $rawPath = [Environment]::GetEnvironmentVariable("Path", "User")
        $sysList = if ($rawPath) { @($rawPath -split ";" | Where-Object { $_ -ne "" }) } else { @() }
        $sysNorm = @($sysList | ForEach-Object { (Normalize-PathString $_).ToLower() })
        $manifestChanged = $false
        $sysChanged = $false

        foreach ($p in $items) {
            $expP = Normalize-PathString (Expand-EnvPath $p -Volumes $m.volumes)
            $normP = $expP.ToLower()
            $inManifest = $manifestNorm -contains $normP
            $inSys = $sysNorm -contains $normP

            if (-not $inManifest -and -not $inSys) {
                Write-Host "  [OK] '$expP' not found in manifest or User PATH." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                if ($inManifest) { Write-Host "  [DRY-RUN] Would remove '$expP' from manifest path_entries." -ForegroundColor DarkCyan }
                if ($inSys) { Write-Host "  [DRY-RUN] Would remove '$expP' from User PATH." -ForegroundColor DarkCyan }
            } else {
                if (-not $manifestChanged -and -not $sysChanged) { Backup-EnvironmentState -ManifestPath $mp }
                if ($inManifest) {
                    $m.path_entries = @($m.path_entries | Where-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() -ne $normP })
                    $manifestNorm = @($manifestNorm | Where-Object { $_ -ne $normP })
                    $manifestChanged = $true
                    Write-Host "  [MANIFEST] Removed from path_entries: $expP" -ForegroundColor Green
                }
                if ($inSys) {
                    $sysList = @($sysList | Where-Object { (Normalize-PathString $_).ToLower() -ne $normP })
                    $sysNorm = @($sysNorm | Where-Object { $_ -ne $normP })
                    $sysChanged = $true
                    Write-Host "  [PATH] Removed from User PATH: $expP" -ForegroundColor Green
                }
            }
        }
        if ($manifestChanged -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($sysChanged -and -not $DryRun) { [Environment]::SetEnvironmentVariable("Path", ($sysList -join ";"), "User") }
    }

    "add-ignore" {
        $items = Resolve-BatchInput -InputItems $Path -FallbackValue $Value
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $ignoreNorm = @($m.audit.ignore_paths | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
        $changed = $false

        foreach ($p in $items) {
            $expP = Normalize-PathString (Expand-EnvPath $p -Volumes $m.volumes)
            $normP = $expP.ToLower()
            $manifestP = Contract-EnvPath $expP -Volumes $m.volumes
            if ($ignoreNorm -contains $normP) {
                Write-Host "  [OK] '$manifestP' is already in audit.ignore_paths." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                Write-Host "  [DRY-RUN] Would add '$manifestP' to audit.ignore_paths." -ForegroundColor DarkCyan
            } else {
                if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                $m.audit.ignore_paths += $manifestP
                $ignoreNorm += $normP
                $changed = $true
                Write-Host "  [IGNORE] Added: $manifestP" -ForegroundColor Green
            }
        }
        if ($changed -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($List -or $items.Count -eq 0) {
            Write-Host "`n[IGNORE LIST] ($($m.audit.ignore_paths.Count)):" -ForegroundColor Cyan
            if ($m.audit.ignore_paths.Count -eq 0) {
                Write-Host "  (empty)" -ForegroundColor DarkGray
            } else {
                foreach ($ig in $m.audit.ignore_paths) { Write-Host "  $ig" -ForegroundColor DarkGray }
            }
        }
    }

    "remove-ignore" {
        $items = Resolve-BatchInput -InputItems $Path -FallbackValue $Value
        if ($items.Count -eq 0 -and -not $List) {
            Write-Error "Usage: envscribe remove-ignore -Path <DIR1,DIR2,...> [-List] [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $ignoreNorm = @($m.audit.ignore_paths | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
        $changed = $false

        foreach ($p in $items) {
            $expP = Normalize-PathString (Expand-EnvPath $p -Volumes $m.volumes)
            $normP = $expP.ToLower()
            if ($ignoreNorm -notcontains $normP) {
                Write-Host "  [OK] '$expP' not found in audit.ignore_paths." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                Write-Host "  [DRY-RUN] Would remove '$expP' from audit.ignore_paths." -ForegroundColor DarkCyan
            } else {
                if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                $m.audit.ignore_paths = @($m.audit.ignore_paths | Where-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() -ne $normP })
                $ignoreNorm = @($ignoreNorm | Where-Object { $_ -ne $normP })
                $changed = $true
                Write-Host "  [IGNORE] Removed: $expP" -ForegroundColor Green
            }
        }
        if ($changed -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($List) {
            Write-Host "`n[IGNORE LIST] ($($m.audit.ignore_paths.Count)):" -ForegroundColor Cyan
            if ($m.audit.ignore_paths.Count -eq 0) {
                Write-Host "  (empty)" -ForegroundColor DarkGray
            } else {
                foreach ($ig in $m.audit.ignore_paths) { Write-Host "  $ig" -ForegroundColor DarkGray }
            }
        }
    }

    "add-clean" {
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $changed = $false

        if ($Path) {
            $items = Resolve-BatchInput -InputItems $Path
            $wtNorm = @($m.cleanup.wipe_targets | ForEach-Object {
                (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower()
            })
            foreach ($p in $items) {
                $expP = Normalize-PathString ((Expand-EnvPath $p -Volumes $m.volumes) -replace '\\\*$', '')
                $normP = $expP.ToLower()
                $manifestEntry = "$(Contract-EnvPath $expP -Volumes $m.volumes)\*"
                if ($wtNorm -contains $normP) {
                    Write-Host "  [OK] '$manifestEntry' is already in cleanup.wipe_targets." -ForegroundColor DarkGray
                } elseif ($DryRun) {
                    Write-Host "  [DRY-RUN] Would add '$manifestEntry' to cleanup.wipe_targets." -ForegroundColor DarkCyan
                } else {
                    if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                    $m.cleanup.wipe_targets += $manifestEntry
                    $wtNorm += $normP
                    $changed = $true
                    Write-Host "  [CLEANUP] Added wipe_target: $manifestEntry" -ForegroundColor Green
                }
            }
        }

        if ($Value) {
            $cmdStr = $Value.Trim()
            if ($m.cleanup.commands -contains $cmdStr) {
                Write-Host "  [OK] Command '$cmdStr' is already in cleanup.commands." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                Write-Host "  [DRY-RUN] Would add '$cmdStr' to cleanup.commands." -ForegroundColor DarkCyan
            } else {
                if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                $m.cleanup.commands += $cmdStr
                $changed = $true
                Write-Host "  [CLEANUP] Added command: $cmdStr" -ForegroundColor Green
            }
        }

        if ($changed -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($List -or (-not $Path -and -not $Value)) {
            Write-Host "`n[CLEANUP WIPE TARGETS] ($($m.cleanup.wipe_targets.Count)):" -ForegroundColor Cyan
            if ($m.cleanup.wipe_targets.Count -eq 0) { Write-Host "  (empty)" -ForegroundColor DarkGray }
            else { foreach ($wt in $m.cleanup.wipe_targets) { Write-Host "  $wt" -ForegroundColor DarkGray } }
            Write-Host "`n[CLEANUP COMMANDS] ($($m.cleanup.commands.Count)):" -ForegroundColor Cyan
            if ($m.cleanup.commands.Count -eq 0) { Write-Host "  (empty)" -ForegroundColor DarkGray }
            else { foreach ($cmd in $m.cleanup.commands) { Write-Host "  $cmd" -ForegroundColor DarkGray } }
        }
    }

    "remove-clean" {
        if (-not $Path -and -not $Value -and -not $List) {
            Write-Error "Usage: envscribe remove-clean [-Path <DIR1,DIR2,...>] [-Value `"<command>`"] [-List] [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $changed = $false

        if ($Path) {
            $items = Resolve-BatchInput -InputItems $Path
            $wtNorm = @($m.cleanup.wipe_targets | ForEach-Object {
                (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower()
            })
            foreach ($p in $items) {
                $expP = Normalize-PathString ((Expand-EnvPath $p -Volumes $m.volumes) -replace '\\\*$', '')
                $normP = $expP.ToLower()
                if ($wtNorm -notcontains $normP) {
                    Write-Host "  [OK] '$expP' not found in cleanup.wipe_targets." -ForegroundColor DarkGray
                } elseif ($DryRun) {
                    Write-Host "  [DRY-RUN] Would remove '$expP' from cleanup.wipe_targets." -ForegroundColor DarkCyan
                } else {
                    if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                    $m.cleanup.wipe_targets = @($m.cleanup.wipe_targets | Where-Object {
                        (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower() -ne $normP
                    })
                    $wtNorm = @($wtNorm | Where-Object { $_ -ne $normP })
                    $changed = $true
                    Write-Host "  [CLEANUP] Removed wipe_target: $expP" -ForegroundColor Green
                }
            }
        }

        if ($Value) {
            $cmdStr = $Value.Trim()
            if ($m.cleanup.commands -notcontains $cmdStr) {
                Write-Host "  [OK] Command '$cmdStr' not found in cleanup.commands." -ForegroundColor DarkGray
            } elseif ($DryRun) {
                Write-Host "  [DRY-RUN] Would remove '$cmdStr' from cleanup.commands." -ForegroundColor DarkCyan
            } else {
                if (-not $changed) { Backup-EnvironmentState -ManifestPath $mp }
                $m.cleanup.commands = @($m.cleanup.commands | Where-Object { $_ -ne $cmdStr })
                $changed = $true
                Write-Host "  [CLEANUP] Removed command: $cmdStr" -ForegroundColor Green
            }
        }

        if ($changed -and -not $DryRun) { Save-Manifest -Data $m -Path $mp }
        if ($List) {
            Write-Host "`n[CLEANUP WIPE TARGETS] ($($m.cleanup.wipe_targets.Count)):" -ForegroundColor Cyan
            if ($m.cleanup.wipe_targets.Count -eq 0) { Write-Host "  (empty)" -ForegroundColor DarkGray }
            else { foreach ($wt in $m.cleanup.wipe_targets) { Write-Host "  $wt" -ForegroundColor DarkGray } }
            Write-Host "`n[CLEANUP COMMANDS] ($($m.cleanup.commands.Count)):" -ForegroundColor Cyan
            if ($m.cleanup.commands.Count -eq 0) { Write-Host "  (empty)" -ForegroundColor DarkGray }
            else { foreach ($cmd in $m.cleanup.commands) { Write-Host "  $cmd" -ForegroundColor DarkGray } }
        }
    }

    "set-link" {
        $hasSafe = $PSBoundParameters.ContainsKey("SafeToWipe")
        $hasNoSafe = $PSBoundParameters.ContainsKey("NoSafeToWipe")
        if (-not $Name -or (-not $hasSafe -and -not $hasNoSafe) -or ($hasSafe -and $hasNoSafe)) {
            Write-Error "Usage: envscribe set-link -Name <id1,id2,...> (-SafeToWipe | -NoSafeToWipe) [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $names = @($Name -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
        $flagVal = if ($hasNoSafe) { $false } else { $true }
        $updated = 0

        foreach ($n in $names) {
            $link = $m.links | Where-Object { $_.name -eq $n } | Select-Object -First 1
            if (-not $link) {
                Write-Host "  [WARN] Link '$n' not found in manifest." -ForegroundColor DarkYellow
                continue
            }
            if ($DryRun) {
                Write-Host "  [DRY-RUN] Would set '$n' safe_to_wipe = $flagVal" -ForegroundColor DarkCyan
            } else {
                $link.safe_to_wipe = $flagVal
                Write-Host "  [SET] $($n): safe_to_wipe = $flagVal" -ForegroundColor Green
                if (-not $flagVal -and $m.cleanup.wipe_targets.Count -gt 0) {
                    $normTgt = (Normalize-PathString (Expand-EnvPath $link.target -Volumes $m.volumes)).ToLower()
                    $filtered = @($m.cleanup.wipe_targets | Where-Object {
                        $wtDir = (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower()
                        $wtDir -ne $normTgt
                    })
                    if ($filtered.Count -lt $m.cleanup.wipe_targets.Count) {
                        $m.cleanup.wipe_targets = $filtered
                        Write-Host "  [CLEANUP] Removed '$($link.target)' from wipe_targets." -ForegroundColor DarkYellow
                    }
                }
                $updated++
            }
        }
        if ($updated -gt 0 -and -not $DryRun) {
            Backup-EnvironmentState -ManifestPath $mp
            Save-Manifest -Data $m -Path $mp
        }
    }

    "remove" {
        if (-not $Name) {
            Write-Error "Usage: envscribe remove -Name <id> [-Restore] [-DryRun]"
            exit 1
        }
        $mp = Resolve-ManifestPath -ExplicitPath $OutPath
        $m = Load-Manifest -Path $mp
        $targetLink = $m.links | Where-Object { $_.name -eq $Name } | Select-Object -First 1
        if (-not $targetLink) {
            Write-Error "Link '$Name' not found in manifest."
            exit 1
        }
        if (-not $DryRun) {
            Backup-EnvironmentState -ManifestPath $mp
        }
        if ($Restore) {
            $src = Expand-EnvPath $targetLink.source -Volumes $m.volumes
            $dst = Expand-EnvPath $targetLink.target -Volumes $m.volumes
            if ($DryRun) {
                Write-Host "  [DRY-RUN] Remove junction '$src' and move files back from '$dst'" -ForegroundColor DarkCyan
            } else {
                if (Test-IsReparsePoint $src) { [System.IO.Directory]::Delete($src) }
                if (Test-Path -LiteralPath $dst) { Move-DirectorySafe -Source $dst -Target $src | Out-Null }
            }
        }
        if (-not $DryRun) {
            $normTgt = (Normalize-PathString (Expand-EnvPath $targetLink.target -Volumes $m.volumes)).ToLower()
            if ($m.cleanup.wipe_targets.Count -gt 0) {
                $m.cleanup.wipe_targets = @($m.cleanup.wipe_targets | Where-Object {
                    $wtDir = (Normalize-PathString ((Expand-EnvPath $_ -Volumes $m.volumes) -replace '\\\*$', '')).ToLower()
                    $wtDir -ne $normTgt
                })
            }
            $m.links = @($m.links | Where-Object { $_.name -ne $Name })
            Save-Manifest -Data $m -Path $mp
            Write-Host "  [REMOVED] '$Name' removed from manifest." -ForegroundColor Green
        } else {
            Write-Host "  [DRY-RUN] Would remove '$Name' from manifest." -ForegroundColor DarkCyan
        }
    }

    default {
        $commands = @(
            @{ Group = "Core";        Cmd = "init";          Args = "[-ManifestPath <path>] [-Scaffold <Drive>] [-Force]"; Desc = "Scan OS and generate initial manifest.json" }
            @{ Group = "Core";        Cmd = "audit";         Args = "[-ManifestPath <path>] [-ShowIgnored]"; Desc = "Verify EnvVars, PATH, Links, and C:\ folders > 500 MB" }
            @{ Group = "Core";        Cmd = "sync";          Args = "[-ManifestPath <path>] [-Prune] [-DryRun]"; Desc = "Detect new or stale entries vs manifest (-Prune removes stale items)" }
            @{ Group = "Core";        Cmd = "apply";         Args = "[-ManifestPath <path>] [-DryRun] [-Only <name>]"; Desc = "Apply manifest safely (with backups & lock check)" }
            @{ Group = "Core";        Cmd = "clean";         Args = "[-ManifestPath <path>] [-Yes] [-DryRun]"; Desc = "Calculate & wipe safe_to_wipe caches and run prune commands" }

            @{ Group = "Links";       Cmd = "add";           Args = "-Name <id> -Type <cache|tool|vault> -Source <p> -Target <p> [-SafeToWipe] [-DryRun]"; Desc = "Move directory, create Junction, and register in manifest" }
            @{ Group = "Links";       Cmd = "remove";        Args = "-Name <id> [-Restore] [-DryRun]"; Desc = "Remove link from manifest (optionally restore files)" }
            @{ Group = "Links";       Cmd = "set-link";      Args = "-Name <id1,id2,...> (-SafeToWipe | -NoSafeToWipe) [-DryRun]"; Desc = "Toggle safe_to_wipe flag for one or more links" }

            @{ Group = "Environment"; Cmd = "add-env";       Args = "-Name <VAR> -Value <VAL> [-SafeToWipe | -NoSafeToWipe] [-NoMigrate] [-DryRun]"; Desc = "Set User EnvVar, migrate old folder if changed, and optionally toggle wipe_targets" }
            @{ Group = "Environment"; Cmd = "remove-env";    Args = "-Name <VAR> [-DryRun]"; Desc = "Remove User EnvVar from registry and manifest" }
            @{ Group = "Environment"; Cmd = "add-path";      Args = "-Path <DIR1,DIR2,...> [-DryRun]"; Desc = "Add one or more directories to User PATH and manifest path_entries" }
            @{ Group = "Environment"; Cmd = "remove-path";   Args = "-Path <DIR1,DIR2,...> [-DryRun]"; Desc = "Remove one or more directories from User PATH and manifest path_entries" }

            @{ Group = "Maintenance"; Cmd = "add-ignore";    Args = "[-Path <DIR1,DIR2,...>] [-List] [-DryRun]"; Desc = "Ignore heavy C:\ folders in audit (no args lists current)" }
            @{ Group = "Maintenance"; Cmd = "remove-ignore"; Args = "-Path <DIR1,DIR2,...> [-List] [-DryRun]"; Desc = "Remove folders from audit.ignore_paths" }
            @{ Group = "Maintenance"; Cmd = "add-clean";     Args = "[-Path <DIR1,DIR2,...>] [-Value `"<cmd>`"] [-List] [-DryRun]"; Desc = "Add wipe_targets or prune commands to cleanup (no args lists current)" }
            @{ Group = "Maintenance"; Cmd = "remove-clean";  Args = "[-Path <DIR1,DIR2,...>] [-Value `"<cmd>`"] [-List] [-DryRun]"; Desc = "Remove wipe_targets or prune commands from cleanup" }
        )

        $maxCmdLen  = ($commands | ForEach-Object { $_.Cmd.Length } | Measure-Object -Maximum).Maximum
        $maxArgsLen = ($commands | ForEach-Object { $_.Args.Length } | Measure-Object -Maximum).Maximum
        $cmdCol     = $maxCmdLen + 2
        $argsCol    = $maxArgsLen + 2
        $descPad    = " " * (2 + $cmdCol + 2)

        $termWidth = 80
        try {
            if ($Host.UI.RawUI.WindowSize.Width -gt 0) {
                $termWidth = $Host.UI.RawUI.WindowSize.Width
            }
        } catch {}

        $maxOneLineLen = 2 + $cmdCol + $argsCol + 60
        $isOneLine = ($termWidth -ge $maxOneLineLen)

        Write-Host "=== ENVSCRIBE CLI - DevDrive & Environment Manager ===" -ForegroundColor Yellow

        $currentGroup = ""
        foreach ($c in $commands) {
            if ($c.Group -ne $currentGroup) {
                $currentGroup = $c.Group
                Write-Host "`n[$currentGroup]" -ForegroundColor Cyan
            }
            $paddedCmd = $c.Cmd.PadRight($cmdCol)
            if ($isOneLine) {
                $paddedArgs = $c.Args.PadRight($argsCol)
                Write-Host "  $paddedCmd$paddedArgs" -NoNewline
                Write-Host "# $($c.Desc)" -ForegroundColor DarkGray
            } else {
                Write-Host "  $paddedCmd$($c.Args)"
                Write-Host "$descPad$($c.Desc)" -ForegroundColor DarkGray
            }
        }
    }
}