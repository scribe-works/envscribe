function Find-ExistingJunctions {
    param(
        [string[]]$Roots,
        [int]$MaxDepth = 4
    )
    $ignoreNames = @("node_modules", ".git", "Application Data", "History", "Temporary Internet Files", "WindowsApps", "WinSxS", "Temp")
    $seenSources = @{}

    function Walk-Dir([string]$Dir, [int]$Depth) {
        if ($Depth -gt $MaxDepth) { return }
        $children = Get-ChildItem -LiteralPath $Dir -Directory -Force -ErrorAction SilentlyContinue
        foreach ($c in $children) {
            if ($ignoreNames -contains $c.Name) { continue }
            if ($Dir -ieq $env:USERPROFILE -and $c.Name -ieq "AppData") { continue }
            if ($c.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                $normSrc = $c.FullName.TrimEnd('\').ToLower()
                if ($seenSources.ContainsKey($normSrc)) { continue }
                $seenSources[$normSrc] = $true
                $target = Get-ReparseTarget $c.FullName
                if ($target) {
                    $script:discovered += [PSCustomObject]@{
                        Source = $c.FullName
                        Target = $target
                    }
                }
            } else {
                Walk-Dir -Dir $c.FullName -Depth ($Depth + 1)
            }
        }
    }

    $script:discovered = @()
    foreach ($r in $Roots) {
        if (Test-Path -LiteralPath $r) {
            Walk-Dir -Dir $r -Depth 1
        }
    }
    return $script:discovered
}

function Get-LinkClassification {
    param([string]$Target)
    $t = $Target.ToLower()
    if ($t -match "\\cache\\" -or $t -match "cache$") {
        return @{ category = "cache"; safe_to_wipe = $false; status = "active" }
    }
    if ($t -match "\\tools\\" -or $t -match "global$") {
        return @{ category = "tool"; safe_to_wipe = $false; status = "active" }
    }
    if ($t -match "backup" -or $t -match "\\vault\\") {
        return @{ category = "vault"; safe_to_wipe = $false; status = "active" }
    }
    return @{ category = "unknown"; safe_to_wipe = $false; status = "review_needed" }
}

function Invoke-DiscoveryScan {
    $scanRoots = @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA) | Select-Object -Unique
    $junctions = Find-ExistingJunctions -Roots $scanRoots -MaxDepth 4

    $links = @()
    $usedNames = @{}
    foreach ($j in $junctions) {
        $contractedSrc = Contract-EnvPath $j.Source
        $leaf = (Split-Path -Leaf $j.Source) -replace '[^a-zA-Z0-9\-]', '-'
        $parentLeaf = (Split-Path -Leaf (Split-Path -Parent $j.Source)) -replace '[^a-zA-Z0-9\-]', '-'
        $name = "$parentLeaf-$leaf".Trim('-').ToLower()
        if ($usedNames.ContainsKey($name)) {
            $usedNames[$name]++
            $name = "$name-$($usedNames[$name])"
        } else {
            $usedNames[$name] = 1
        }

        $cls = Get-LinkClassification -Target $j.Target
        $links += [PSCustomObject]@{
            name         = $name
            category     = $cls.category
            source       = $contractedSrc
            target       = $j.Target
            safe_to_wipe = $cls.safe_to_wipe
            status       = $cls.status
        }
    }

    # Scan User EnvVars (non-secret, path-like or known dev vars)
    $secretPattern = "(TOKEN|KEY|SECRET|PASS|PWD|AUTH|CREDENTIAL)"
    $devVarPattern = "(CACHE|HOME|PREFIX|TEMP|TMP|PATH|DIR|INSTALL|ROOT|BIN)"
    $userVars = [Environment]::GetEnvironmentVariables("User")
    $envObj = [ordered]@{}
    foreach ($k in ($userVars.Keys | Sort-Object)) {
        if ($k -ieq "Path" -or $k -ieq "ENVCFG_PATH" -or $k -match $secretPattern -or $k -match "^OneDrive") { continue }
        $v = [string]$userVars[$k]
        if (($v -match "^[D-Zd-z]:\\") -or ($k -match $devVarPattern -and $v -match "^[A-Za-z]:\\")) {
            $envObj[$k] = $v
        }
    }

    $winAppsExpanded = Normalize-PathString (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps")
    $userPathRaw = [Environment]::GetEnvironmentVariable("Path", "User")
    $pathEntries = @()
    if ($userPathRaw) {
        $pathEntries = @($userPathRaw -split ";" | Where-Object {
            if ([string]::IsNullOrWhiteSpace($_)) { return $false }
            $norm = Normalize-PathString $_
            ($_ -notmatch "^%USERPROFILE%\\AppData\\Local\\Microsoft\\WindowsApps") -and ($norm -ine $winAppsExpanded)
        })
    }

    return [PSCustomObject]@{
        links        = $links
        env_vars     = [PSCustomObject]$envObj
        path_entries = $pathEntries
    }
}

function Invoke-EnvscribeInit {
    param(
        [string]$OutPath,
        [string]$ScaffoldDrive,
        [switch]$Force
    )
    if ($ScaffoldDrive) {
        $drv = $ScaffoldDrive.TrimEnd('\').TrimEnd(':') + ":"
        $stdDirs = @("$drv\Tools", "$drv\Tools\bin", "$drv\Cache", "$drv\Temp", "$drv\Projects", "$drv\Symbols")
        foreach ($d in $stdDirs) {
            if (-not (Test-Path -LiteralPath $d)) {
                New-Item -ItemType Directory -Path $d -Force | Out-Null
                Write-Host "[SCAFFOLD] Created: $d" -ForegroundColor Green
            }
        }
    }

    $targetPath = Get-ManifestPath -ExplicitPath $OutPath
    if (-not $targetPath) {
        $defaultPath = Join-Path $env:USERPROFILE ".config\envscribe\manifest.json"
        $inputPath = Read-Host "Enter path for new manifest.json [default: $defaultPath]"
        $targetPath = if ([string]::IsNullOrWhiteSpace($inputPath)) { $defaultPath } else { $inputPath }
    }

    if (Test-Path -LiteralPath $targetPath) {
        $curEnv = [Environment]::GetEnvironmentVariable("ENVCFG_PATH", "User")
        if ($curEnv -ne $targetPath) {
            [Environment]::SetEnvironmentVariable("ENVCFG_PATH", $targetPath, "User")
            $env:ENVCFG_PATH = $targetPath
            Write-Host "[ENV] Bound ENVCFG_PATH = $targetPath" -ForegroundColor Green
        }
        if (-not $Force) {
            Write-Host "[WARN] Manifest already exists at '$targetPath'. Use 'envscribe sync' to update it or 'envscribe init -Force' to recreate." -ForegroundColor Yellow
            return
        }
        Backup-EnvironmentState -ManifestPath $targetPath
        Write-Host "[INIT] Overwriting existing manifest at '$targetPath' (-Force)..." -ForegroundColor Yellow
    }

    Write-Host "[INIT] Scanning current Windows environment (read-only)..." -ForegroundColor Cyan
    $scan = Invoke-DiscoveryScan

    $baseDirs = @()
    foreach ($l in $scan.links) {
        if ($l.target -match "^([A-Za-z]:\\[^\\]+)") {
            $baseDirs += $matches[1]
        }
    }
    $baseDirs = @($baseDirs | Select-Object -Unique | Sort-Object)

    $refsVol = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystem -eq "ReFS" -and $_.DriveLetter } | Select-Object -First 1
    $topDevDrive = ($scan.links | Where-Object { $_.category -in @("cache", "tool") -and $_.target -match "^([A-Za-z]:)" } | ForEach-Object { $matches[1] } | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
    $detectedVault = ($scan.links | Where-Object { $_.category -eq "vault" -and $_.target -match "^([A-Za-z]:)" } | ForEach-Object { $matches[1] } | Select-Object -First 1)
    $devDriveVal = if ($ScaffoldDrive) { $ScaffoldDrive.TrimEnd('\') } elseif ($refsVol) { "$($refsVol.DriveLetter):" } elseif ($topDevDrive) { $topDevDrive } else { "" }

    $volumesObj = [ordered]@{
        system    = "C:"
        dev_drive = $devDriveVal
    }
    if ($detectedVault -and ($detectedVault -ine $devDriveVal)) {
        $volumesObj["vault"] = $detectedVault
    }

    $contractedBaseDirs = @($baseDirs | ForEach-Object { Contract-EnvPath $_ -Volumes $volumesObj })
    $contractedEnv = [ordered]@{}
    foreach ($prop in $scan.env_vars.PSObject.Properties) {
        $val = [string]$prop.Value
        if ($val -match "^[A-Za-z]:\\") {
            $val = Contract-EnvPath (Normalize-PathString $val) -Volumes $volumesObj
        }
        $contractedEnv[$prop.Name] = $val
    }
    $contractedPaths = @($scan.path_entries | ForEach-Object { Contract-EnvPath (Normalize-PathString $_) -Volumes $volumesObj })
    foreach ($l in $scan.links) {
        $l.target = Contract-EnvPath (Normalize-PathString $l.target) -Volumes $volumesObj
    }

    $manifest = [ordered]@{
        schema_version   = "1.0"
        machine_id       = $env:COMPUTERNAME
        volumes          = $volumesObj
        base_directories = $contractedBaseDirs
        env_vars         = [PSCustomObject]$contractedEnv
        path_entries     = $contractedPaths
        links            = $scan.links
        cleanup          = [ordered]@{
            wipe_targets = @()
            commands     = @()
        }
        audit            = [ordered]@{
            ignore_paths = @()
        }
    }

    Save-Manifest -Data $manifest -Path $targetPath

    $currentEnvCfg = [Environment]::GetEnvironmentVariable("ENVCFG_PATH", "User")
    if ($currentEnvCfg -ne $targetPath) {
        [Environment]::SetEnvironmentVariable("ENVCFG_PATH", $targetPath, "User")
        $env:ENVCFG_PATH = $targetPath
        Write-Host "[ENV] Set ENVCFG_PATH = $targetPath" -ForegroundColor Green
    }

    Write-Host "`n[DONE] Initial manifest created with $($scan.links.Count) links and $(($scan.env_vars.PSObject.Properties | Measure-Object).Count) env vars." -ForegroundColor Yellow
    Write-Host "Next step: review '$targetPath' and run 'envscribe audit'." -ForegroundColor Yellow
}

function Invoke-EnvscribeSync {
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [switch]$Prune,
        [switch]$DryRun
    )
    $m = Load-Manifest -Path $ManifestPath
    $scan = Invoke-DiscoveryScan

    Write-Host "=== ENVSCRIBE SYNC ===" -ForegroundColor Yellow
    $changed = 0

    # 1. Links
    $existingSources = @{}
    foreach ($l in $m.links) {
        $existingSources[(Normalize-PathString (Expand-EnvPath $l.source -Volumes $m.volumes)).ToLower()] = $l
    }
    foreach ($found in $scan.links) {
        $expanded = (Normalize-PathString (Expand-EnvPath $found.source -Volumes $m.volumes)).ToLower()
        if (-not $existingSources.ContainsKey($expanded)) {
            $found.target = Contract-EnvPath (Normalize-PathString $found.target) -Volumes $m.volumes
            Write-Host "  [NEW LINK] $($found.source) -> $($found.target) ($($found.category))" -ForegroundColor Green
            if (-not $DryRun) {
                $m.links += $found
                $changed++
            }
        }
    }
    $staleLinkNames = @()
    foreach ($l in $m.links) {
        $src = Expand-EnvPath $l.source -Volumes $m.volumes
        $tgt = Expand-EnvPath $l.target -Volumes $m.volumes
        if (-not (Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath $tgt)) {
            if ($Prune) {
                if ($DryRun) {
                    Write-Host "  [DRY-RUN] Would prune stale link: '$($l.name)'" -ForegroundColor DarkCyan
                } else {
                    Write-Host "  [PRUNED LINK] '$($l.name)'" -ForegroundColor DarkYellow
                    $staleLinkNames += $l.name
                    $changed++
                }
            } else {
                Write-Host "  [STALE LINK] '$($l.name)': neither source ($src) nor target ($tgt) exists." -ForegroundColor DarkYellow
            }
        }
    }
    if ($staleLinkNames.Count -gt 0 -and -not $DryRun) {
        $m.links = @($m.links | Where-Object { $staleLinkNames -notcontains $_.name })
    }

    # 2. EnvVars
    foreach ($prop in $scan.env_vars.PSObject.Properties) {
        $normScanned = if ($prop.Value -match "^[A-Za-z]:\\") { Normalize-PathString $prop.Value } else { $prop.Value }
        $contractedScanned = if ($prop.Value -match "^[A-Za-z]:\\") { Contract-EnvPath $normScanned -Volumes $m.volumes } else { $prop.Value }
        $existingProp = $m.env_vars.PSObject.Properties[$prop.Name]
        if (-not $existingProp) {
            Write-Host "  [NEW ENV] $($prop.Name) = $contractedScanned" -ForegroundColor Green
            if (-not $DryRun) {
                $m.env_vars | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $contractedScanned -Force
                $changed++
            }
        } else {
            $expandedExisting = Expand-EnvPath $existingProp.Value -Volumes $m.volumes
            $normExisting = if ($expandedExisting -match "^[A-Za-z]:\\") { Normalize-PathString $expandedExisting } else { $expandedExisting }
            if ($normExisting -ne $normScanned) {
                Write-Host "  [UPDATED ENV] $($prop.Name): '$($existingProp.Value)' -> '$contractedScanned'" -ForegroundColor Cyan
                if (-not $DryRun) {
                    $m.env_vars | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $contractedScanned -Force
                    $changed++
                }
            }
        }
    }
    $envNames = @($m.env_vars.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($eName in $envNames) {
        if (-not [Environment]::GetEnvironmentVariable($eName, "User")) {
            if ($Prune) {
                if ($DryRun) {
                    Write-Host "  [DRY-RUN] Would prune stale env: '$eName'" -ForegroundColor DarkCyan
                } else {
                    Write-Host "  [PRUNED ENV] '$eName'" -ForegroundColor DarkYellow
                    $m.env_vars.PSObject.Properties.Remove($eName)
                    $changed++
                }
            } else {
                Write-Host "  [STALE ENV] '$eName' is in manifest but missing from User EnvVars." -ForegroundColor DarkYellow
            }
        }
    }

    # 3. User PATH
    $manifestPathNorm = @($m.path_entries | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
    $sysPathNorm = @($scan.path_entries | ForEach-Object { (Normalize-PathString $_).ToLower() })
    foreach ($p in $scan.path_entries) {
        $normP = (Normalize-PathString $p).ToLower()
        if ($manifestPathNorm -notcontains $normP) {
            $contractedP = Contract-EnvPath (Normalize-PathString $p) -Volumes $m.volumes
            Write-Host "  [NEW PATH] $contractedP" -ForegroundColor Green
            if (-not $DryRun) {
                $m.path_entries += $contractedP
                $manifestPathNorm += $normP
                $changed++
            }
        }
    }
    $stalePaths = @()
    foreach ($p in $m.path_entries) {
        $normP = (Normalize-PathString (Expand-EnvPath $p -Volumes $m.volumes)).ToLower()
        if ($sysPathNorm -notcontains $normP) {
            if ($Prune) {
                if ($DryRun) {
                    Write-Host "  [DRY-RUN] Would prune stale path: '$p'" -ForegroundColor DarkCyan
                } else {
                    Write-Host "  [PRUNED PATH] '$p'" -ForegroundColor DarkYellow
                    $stalePaths += $normP
                    $changed++
                }
            } else {
                Write-Host "  [STALE PATH] '$p' is in manifest but missing from User PATH." -ForegroundColor DarkYellow
            }
        }
    }
    if ($stalePaths.Count -gt 0 -and -not $DryRun) {
        $m.path_entries = @($m.path_entries | Where-Object { $stalePaths -notcontains (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
    }

    if ($DryRun) {
        Write-Host "`n[DRY-RUN] No changes written to manifest." -ForegroundColor DarkCyan
    } elseif ($changed -gt 0) {
        Save-Manifest -Data $m -Path $ManifestPath
    } else {
        Write-Host "  [OK] Manifest is in sync with OS (Links, EnvVars, PATH)." -ForegroundColor Green
    }
}