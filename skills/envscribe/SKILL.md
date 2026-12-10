---
name: envscribe
description: Manage, audit, sync, clean, and scale the DevDrive environment (Tools, Cache, Temp, Vault, Junctions, EnvVars). Use when installing new dev software, troubleshooting disk space on C:\, auditing broken links, or syncing workstation manifests.
---

# Envscribe Agent Protocol

## Invariants (STRICT)
1. **Never** store secrets, tokens, or credentials inside `manifest.json` or `Cache`.
2. **Never** symlink vendor root directories in `AppData`. Target leaf `cache`, `bin`, or `downloads` folders only.
3. **Never** run `apply` or `clean` destructively without running `-DryRun` first and getting user confirmation.
4. **Classify before moving:**
   - Runtimes, SDKs, CLI tools, models, `pipx` -> `Tools`
   - Regenerable downloads, build artifacts, package stores -> `Cache`
   - Personal backups -> `Vault` (separate from DevDrive if possible)
   - Configs, chat history, auth state -> Keep on `System (C:\)`
5. **Prefer native Environment Variables** over Directory Junctions whenever supported.
6. **Keep manifests portable:** `manifest.json` supports `%USERPROFILE%`, `%LOCALAPPDATA%`, `%APPDATA%`, `%DEVDRIVE%`, `%VAULT%`, and `audit.ignore_paths` to silence intentional folders on `C:\`.

## CLI Interface (`envscribe`)
- `envscribe init [-Scaffold <Drive>]` — Scan current OS and generate initial `manifest.json` without modifying files.
- `envscribe audit [-ShowIgnored]` — Verify EnvVars, PATH, Junctions, semantic rules, and scan `C:\` for folders > 500 MB (`-ShowIgnored` also measures and lists `audit.ignore_paths`).
- `envscribe sync [-Prune] [-DryRun]` — Detect drift between OS and `manifest.json` (`-Prune` removes stale items).
- `envscribe apply [-DryRun] [-Only <name>]` — Idempotently apply manifest with automatic backups and lock checks.
- `envscribe clean [-Yes] [-DryRun]` — Calculate reclaimable size, prompt for confirmation, and wipe `safe_to_wipe` caches.
- `envscribe add -Name <id> -Type <cache|tool|vault> -Source <path> -Target <path> [-SafeToWipe] [-DryRun]`
- `envscribe set-link -Name <id1,id2,...> -SafeToWipe:$true|$false [-DryRun]` — Toggle `safe_to_wipe` for existing links.
- `envscribe add-env -Name <VAR> -Value <path> [-SafeToWipe[:$true|$false]] [-NoMigrate] [-DryRun]` — Sets EnvVar, migrates existing directory if changed, and optionally adds/removes it in `cleanup.wipe_targets`.
- `envscribe remove-env -Name <VAR> [-DryRun]` — Removes EnvVar from registry and `manifest.json`.
- `envscribe add-path -Path <dir1,dir2,...> [-DryRun]` — Adds one or more directories to User PATH and `path_entries`.
- `envscribe remove-path -Path <dir1,dir2,...> [-DryRun]` — Removes one or more directories from User PATH and `path_entries`.
- `envscribe add-ignore [-Path <dir1,dir2,...>] [-List] [-DryRun]` — Adds folders to `audit.ignore_paths` (call with no args or `-List` to view current list).
- `envscribe remove-ignore -Path <dir1,dir2,...> [-List] [-DryRun]` — Removes folders from `audit.ignore_paths` (`-List` prints updated list).
- `envscribe add-clean [-Path <dir1,dir2,...>] [-Value "<cmd>"] [-DryRun]` — Adds `cleanup.wipe_targets` or native prune commands (`cleanup.commands`).
- `envscribe remove-clean [-Path <dir1,dir2,...>] [-Value "<cmd>"] [-DryRun]` — Removes `cleanup.wipe_targets` or `cleanup.commands`.
- `envscribe remove -Name <id> [-Restore] [-DryRun]`