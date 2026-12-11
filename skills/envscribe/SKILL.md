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

## Manifest Resolution
- Active manifest path is read from User EnvVar `ENVCFG_PATH` (default: `%USERPROFILE%\.config\envscribe\manifest.json`) or overridden on any command via `-ManifestPath <path>`.

## CLI Interface (`envscribe`)
- `envscribe init [-Scaffold <Drive>] [-Force]` — **OS -> New Manifest**: scan OS and write `manifest.json` from scratch (never overwrites existing unless `-Force` is passed, which backs up first and resets `ignore_paths`, `cleanup`, and custom `safe_to_wipe`).
- `envscribe audit [-ShowIgnored]` — Read-only check: EnvVars, PATH, Junctions, semantic rules, and `C:\` folders > 500 MB (`-ShowIgnored` includes `audit.ignore_paths`).
- `envscribe sync [-Prune] [-DryRun]` — **OS -> Manifest**: import new/updated OS entries into `manifest.json` (`-Prune` removes stale entries from `manifest.json`, not from OS).
- `envscribe apply [-DryRun] [-Only <name>]` — **Manifest -> OS**: idempotently apply `manifest.json` to OS with automatic backups and lock checks.
- `envscribe clean [-Yes] [-DryRun]` — Calculate reclaimable size, prompt for confirmation, and wipe `safe_to_wipe` caches.
- `envscribe help` — Show full CLI usage.
- `envscribe add -Name <id> -Type <cache|tool|vault> -Source <path> -Target <path> [-SafeToWipe] [-DryRun]`
- `envscribe set-link -Name <id1,id2,...> (-SafeToWipe | -NoSafeToWipe) [-DryRun]` — Toggle `safe_to_wipe` for existing links.
- `envscribe add-env -Name <VAR> -Value <path> [-SafeToWipe | -NoSafeToWipe] [-NoMigrate] [-DryRun]` — Sets EnvVar, migrates existing directory if changed, and optionally adds/removes it in `cleanup.wipe_targets`.
- `envscribe remove-env -Name <VAR> [-DryRun]` — Removes EnvVar from registry and `manifest.json`.
- `envscribe add-path -Path <dir1,dir2,...> [-DryRun]` — Adds one or more directories to User PATH and `path_entries`.
- `envscribe remove-path -Path <dir1,dir2,...> [-DryRun]` — Removes one or more directories from User PATH and `path_entries`.
- `envscribe add-ignore [-Path <dir1,dir2,...>] [-List] [-DryRun]` — Adds folders to `audit.ignore_paths` (call with no args or `-List` to view current list).
- `envscribe remove-ignore -Path <dir1,dir2,...> [-List] [-DryRun]` — Removes folders from `audit.ignore_paths` (`-List` prints updated list).
- `envscribe add-clean [-Path <dir1,dir2,...>] [-Value "<cmd>"] [-List] [-DryRun]` — Adds `cleanup.wipe_targets` (pass directory paths; `\*` is normalized automatically) or `cleanup.commands` (no args or `-List` prints current lists).
- `envscribe remove-clean [-Path <dir1,dir2,...>] [-Value "<cmd>"] [-List] [-DryRun]` — Removes `cleanup.wipe_targets` or `cleanup.commands` (`-List` prints updated lists).
- `envscribe remove -Name <id> [-Restore] [-DryRun]`