$DriverDir = Split-Path -Parent $PSScriptRoot
$LibDir = Join-Path $DriverDir "lib"
. (Join-Path $LibDir "Manifest.ps1")
. (Join-Path $LibDir "FsOps.ps1")
. (Join-Path $LibDir "Discovery.ps1")

Describe "Envscribe Core Unit Tests" {
    It "Contract-EnvPath replaces APPDATA and USERPROFILE properly" {
        $sample = Join-Path $env:LOCALAPPDATA "node-gyp"
        Contract-EnvPath $sample | Should Be "%LOCALAPPDATA%\node-gyp"

        $sample2 = Join-Path $env:USERPROFILE ".vscode\extensions"
        Contract-EnvPath $sample2 | Should Be "%USERPROFILE%\.vscode\extensions"
    }

    It "Expand-EnvPath restores full path" {
        $expanded = Expand-EnvPath "%USERPROFILE%\.cache"
        $expanded | Should Be (Join-Path $env:USERPROFILE ".cache")
    }

    It "Normalize-PathString collapses duplicate slashes and trims trailing backslash" {
        Normalize-PathString "F:\\Cache\\pip\\" | Should Be "F:\Cache\pip"
        Normalize-PathString "\\server\share\\folder\\" | Should Be "\\server\share\folder"
    }

    It "Contract-EnvPath and Expand-EnvPath support Volumes tokens" {
        $vols = [PSCustomObject]@{ dev_drive = "F:"; vault = "E:" }
        Contract-EnvPath "F:\Cache\pip" -Volumes $vols | Should Be "%DEVDRIVE%\Cache\pip"
        Contract-EnvPath "E:\iPhoneBackup" -Volumes $vols | Should Be "%VAULT%\iPhoneBackup"
        Expand-EnvPath "%DEVDRIVE%\Tools\bin" -Volumes $vols | Should Be "F:\Tools\bin"
        Expand-EnvPath "%VAULT%\iPhoneBackup" -Volumes $vols | Should Be "E:\iPhoneBackup"
    }

    It "Resolve-BatchInput splits comma-separated strings from CLI shim" {
        $res = Resolve-BatchInput -InputItems @("C:\A,C:\B", " C:\C ")
        $res.Count | Should Be 3
        $res[0] | Should Be "C:\A"
        $res[1] | Should Be "C:\B"
        $res[2] | Should Be "C:\C"
    }

    It "Save-Manifest and Load-Manifest roundtrip preserves arrays and defaults audit.ignore_paths" {
        $tmp = Join-Path $env:TEMP "envscribe_test_manifest.json"
        $data = [ordered]@{
            schema_version   = "1.0"
            machine_id       = "TEST-PC"
            base_directories = @("F:\Cache")
            env_vars         = @{ PIP_CACHE_DIR = "F:\Cache\pip" }
            path_entries     = @("F:\Tools\bin")
            links            = @()
            cleanup          = @{ wipe_targets = @(); commands = @() }
        }
        Save-Manifest -Data $data -Path $tmp
        $loaded = Load-Manifest -Path $tmp
        $loaded.machine_id | Should Be "TEST-PC"
        $loaded.base_directories.Count | Should Be 1
        $loaded.audit.ignore_paths.Count | Should Be 0
        Remove-Item $tmp -Force
    }

    It "Test-IsSubPath detects nested paths accurately" {
        Test-IsSubPath -Parent "F:\Cache" -Child "F:\Cache\pip" | Should Be $true
        Test-IsSubPath -Parent "F:\Cache" -Child "F:\Cache" | Should Be $false
        Test-IsSubPath -Parent "F:\Cache" -Child "F:\Cache2\pip" | Should Be $false
    }

    It "Backup-EnvironmentState creates both env and manifest snapshots" {
        $tmpDir = Join-Path $env:TEMP ("envscribe_bkp_" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        $mp = Join-Path $tmpDir "manifest.json"
        '{"schema_version":"1.0"}' | Set-Content -Path $mp -Encoding UTF8

        Backup-EnvironmentState -ManifestPath $mp

        $bkpDir = Join-Path $tmpDir ".envscribe"
        @(Get-ChildItem -Path $bkpDir -Filter "backup-*.json").Count | Should Be 1
        @(Get-ChildItem -Path $bkpDir -Filter "manifest-*.json").Count | Should Be 1
        Remove-Item -Path $tmpDir -Recurse -Force
    }

    It "Get-LinkClassification classifies cache, tool, vault, and unknown targets with safe_to_wipe disabled by default" {
        $cacheCls = Get-LinkClassification -Target "F:\Cache\pip"
        $cacheCls.category | Should Be "cache"
        $cacheCls.safe_to_wipe | Should Be $false
        (Get-LinkClassification -Target "F:\Tools\npm-global").category | Should Be "tool"
        (Get-LinkClassification -Target "E:\iPhoneBackup").category | Should Be "vault"
        (Get-LinkClassification -Target "D:\Misc\Data").category | Should Be "unknown"
    }

    It "Test-DirectoryLocked returns false for unlocked dir and true when file handle is open" {
        $tmpDir = Join-Path $env:TEMP ("envscribe_lock_" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
        Test-DirectoryLocked $tmpDir | Should Be $false

        $lockFile = Join-Path $tmpDir "lock.txt"
        $fs = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            Test-DirectoryLocked $tmpDir | Should Be $true
        } finally {
            $fs.Close()
            Remove-Item -Path $tmpDir -Recurse -Force
        }
    }

    It "envscribe.ps1 rejects unknown flags via CmdletBinding" {
        $cli = Join-Path $DriverDir "envscribe.ps1"
        { & $cli help -UnknownFlagTest } | Should Throw
    }
}