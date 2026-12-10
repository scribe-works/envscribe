function Invoke-EnvscribeAudit {
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [switch]$ShowIgnored
    )
    $m = Load-Manifest -Path $ManifestPath
    Write-Host "=== ENVSCRIBE AUDIT ($($m.machine_id)) ===" -ForegroundColor Yellow
    Write-Host "Manifest: $ManifestPath" -ForegroundColor DarkGray
    if ($m.volumes) {
        $volLine = "Volumes: System=$($m.volumes.system), DevDrive=$($m.volumes.dev_drive)"
        if ($m.volumes.vault) { $volLine += ", Vault=$($m.volumes.vault)" }
        Write-Host $volLine -ForegroundColor DarkGray
    }
    if ($m.base_directories.Count -gt 0) {
        Write-Host "Base Dirs: $($m.base_directories -join ', ')" -ForegroundColor DarkGray
    }

    Write-Host "`n[1] Environment Variables:" -ForegroundColor Cyan
    foreach ($prop in $m.env_vars.PSObject.Properties) {
        $actual = [Environment]::GetEnvironmentVariable($prop.Name, "User")
        $expected = Expand-EnvPath $prop.Value -Volumes $m.volumes
        $normActual = if ($actual -and $actual -match "^[A-Za-z]:\\") { Normalize-PathString $actual } else { $actual }
        $normExpected = if ($expected -and $expected -match "^[A-Za-z]:\\") { Normalize-PathString $expected } else { $expected }
        if ($normActual -eq $normExpected) {
            Write-Host "  [OK] $($prop.Name) = $actual" -ForegroundColor Green
        } elseif (-not $actual) {
            Write-Host "  [MISSING] $($prop.Name) (expected '$expected')" -ForegroundColor Red
        } else {
            Write-Host "  [DRIFT] $($prop.Name): expected '$expected', actual '$actual'" -ForegroundColor Red
        }
    }

    Write-Host "`n[2] User PATH:" -ForegroundColor Cyan
    $rawPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $userPathNorm = @()
    if ($rawPath) {
        $userPathNorm = $rawPath -split ";" | Where-Object { $_ -ne "" } | ForEach-Object { (Normalize-PathString $_).ToLower() }
    }
    foreach ($p in ($m.path_entries | Sort-Object)) {
        $expP = Expand-EnvPath $p -Volumes $m.volumes
        if ($userPathNorm -contains (Normalize-PathString $expP).ToLower()) {
            Write-Host "  [OK] $expP" -ForegroundColor Green
        } else {
            Write-Host "  [MISSING] $expP" -ForegroundColor Red
        }
    }

    Write-Host "`n[3] Links (Junctions/Symlinks):" -ForegroundColor Cyan
    $grouped = $m.links | Group-Object -Property category
    foreach ($cat in @("tool", "cache", "vault", "unknown")) {
        $group = $grouped | Where-Object { $_.Name -eq $cat }
        if (-not $group) { continue }
        Write-Host "  [$($cat.ToUpper())] ($($group.Count)):" -ForegroundColor Gray
        foreach ($link in ($group.Group | Sort-Object -Property name)) {
            $src = Expand-EnvPath $link.source -Volumes $m.volumes
            $tgt = Expand-EnvPath $link.target -Volumes $m.volumes
            if (Test-IsReparsePoint $src) {
                $actualTgt = Get-ReparseTarget $src
                if (-not (Test-Path -LiteralPath $tgt)) {
                    Write-Host "    [BROKEN] $($link.name): target missing '$tgt'" -ForegroundColor Red
                } elseif ($actualTgt -and ((Normalize-PathString $actualTgt) -ine (Normalize-PathString $tgt))) {
                    Write-Host "    [DRIFT] $($link.name): points to '$actualTgt', expected '$tgt'" -ForegroundColor Red
                } else {
                    Write-Host "    [OK] $($link.name): $src -> $tgt" -ForegroundColor Green
                }
            } elseif (Test-Path -LiteralPath $src) {
                Write-Host "    [CONFLICT] $($link.name): '$src' is a regular folder, not a link!" -ForegroundColor Red
            } else {
                Write-Host "    [MISSING] $($link.name): $src -> $tgt" -ForegroundColor Red
            }
        }
    }

    Write-Host "`n[4] Semantic Checks:" -ForegroundColor Cyan
    $warnings = 0
    $pipx = $m.env_vars.PSObject.Properties["PIPX_HOME"]
    if ($pipx) {
        $pipxVal = Expand-EnvPath $pipx.Value -Volumes $m.volumes
        if ($pipxVal -match "\\Cache\\") {
            Write-Host "  [WARN] PIPX_HOME points to Cache ('$pipxVal'). Installed CLI tools belong in Tools." -ForegroundColor DarkYellow
            $warnings++
        }
    }
    $npmPrefix = $m.env_vars.PSObject.Properties["NPM_CONFIG_PREFIX"]
    if ($npmPrefix) {
        $npmVal = Normalize-PathString (Expand-EnvPath $npmPrefix.Value -Volumes $m.volumes)
        if ($userPathNorm -notcontains $npmVal.ToLower()) {
            Write-Host "  [WARN] NPM_CONFIG_PREFIX ('$npmVal') is not in User PATH." -ForegroundColor DarkYellow
            $warnings++
        }
    }
    if ($warnings -eq 0) {
        Write-Host "  [OK] No semantic issues detected." -ForegroundColor Green
    }

    Write-Host "`n[5] Heavy unmanaged folders on C:\ (> 500 MB):" -ForegroundColor Cyan
    $ignoredNorm = @($m.audit.ignore_paths | ForEach-Object { (Normalize-PathString (Expand-EnvPath $_ -Volumes $m.volumes)).ToLower() })
    $skippedCount = 0
    $scanRoots = @($env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA) | Select-Object -Unique
    $heavyFolders = @()
    $ignoredFolders = @()
    foreach ($root in $scanRoots) {
        Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
            if ($root -ieq $env:USERPROFILE -and $_.Name -ieq "AppData") { return }
            $isIgnored = $ignoredNorm -contains (Normalize-PathString $_.FullName).ToLower()
            if ($isIgnored -and -not $ShowIgnored) {
                $skippedCount++
                return
            }
            if (-not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                $sum = (Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                $entry = [PSCustomObject]@{
                    SizeBytes = $sum
                    SizeGB    = [math]::Round($sum / 1GB, 2)
                    Path      = $_.FullName
                }
                if ($isIgnored) {
                    $ignoredFolders += $entry
                } elseif ($sum -gt 500MB) {
                    $heavyFolders += $entry
                }
            }
        }
    }
    if ($heavyFolders.Count -eq 0) {
        Write-Host "  [OK] No unmanaged folders > 500 MB found." -ForegroundColor Green
    } else {
        $heavyFolders | Sort-Object -Property SizeBytes -Descending | ForEach-Object {
            Write-Host "  [WARN] $($_.SizeGB) GB : $($_.Path)" -ForegroundColor DarkYellow
        }
    }
    if ($ShowIgnored -and $ignoredFolders.Count -gt 0) {
        $ignoredFolders | Sort-Object -Property SizeBytes -Descending | ForEach-Object {
            Write-Host "  [IGNORED] $($_.SizeGB) GB : $($_.Path)" -ForegroundColor DarkGray
        }
    } elseif ($skippedCount -gt 0) {
        Write-Host "  [INFO] Skipped $skippedCount ignored path(s). Use -ShowIgnored to inspect." -ForegroundColor DarkGray
    }
}