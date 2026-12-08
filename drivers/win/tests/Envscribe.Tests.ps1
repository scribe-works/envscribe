$LibDir = Join-Path (Split-Path -Parent $PSScriptRoot) "lib"
. (Join-Path $LibDir "Manifest.ps1")
. (Join-Path $LibDir "FsOps.ps1")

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

    It "Save-Manifest and Load-Manifest roundtrip preserves arrays" {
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
        Remove-Item $tmp -Force
    }
}