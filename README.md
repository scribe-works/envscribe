# Envscribe

**Envscribe** is a lightweight, zero-dependency environment & DevDrive manager for Windows 11. It separates a **public declarative engine** (`envscribe`) from your **private workstation manifest** (e.g., `my-env-config` or `dotfiles-env`), allowing reproducible setup, drift auditing, safe directory junction migrations, and cache cleanup.

## Core Features
- **Discovery-First (`init` / `sync`):** Scans your existing `EnvVars`, `PATH`, and `Junctions/Symlinks` to generate a `manifest.json` without modifying the OS.
- **Safe Migrations (`apply`):** Uses `robocopy` + process lock checks + automatic `EnvVars`/`PATH` backups before making changes. Supports `-DryRun` and `-Only <name>`.
- **Drift & Bloat Audit (`audit`):** Detects missing/broken links, env drift, semantic misconfigurations, and rogue folders `> 500 MB` on `C:\`.
- **Agent-Ready:** Includes an open-standard `SKILL.md` for AI coding assistants.

## Quick Start
1. Clone this repository.
2. Run `.\install.ps1` (registers `envscribe.cmd` in your `Tools\bin` and adds it to `PATH`).
3. Run `envscribe init` to snapshot your current environment into a private `manifest.json` (location stored in `$env:ENVCFG_PATH`).
4. Review your `manifest.json`, then run `envscribe audit`.