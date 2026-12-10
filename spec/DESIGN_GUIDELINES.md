# Envscribe Design & Development Guidelines

## 1. Architectural Invariants
- **Zero-Knowledge Engine:** Public code must NEVER contain hardcoded personal drive letters (`F:\`), machine names, or private config repo paths (`my-env-config`).
- **Bootstrap vs. Managed State:** `install.ps1` / `uninstall.ps1` manage the global CLI shim and `ENVCFG_PATH`. `manifest.json` manages only user environment assets (`EnvVars`, `PATH`, `Links`, `Cleanup`).
- **Safety First:** Any command that mutates the filesystem or registry MUST support `-DryRun` and create an environment snapshot backup before applying changes.

## 2. CLI & UX Conventions
- **Unified Parameter Names:**
  - Use `-ManifestPath` (aliases: `-OutPath`, `-ConfigPath`) for manifest file paths.
  - Use `-BinDir` (alias: `-BinPath`) for CLI shim directories.
  - Use `-DryRun` for simulation mode and `-Help` for command usage.
- **Interactive Prompt Rule:**
  - If a required path is missing from both CLI flags and `ENVCFG_PATH`, prompt the user interactively with a neutral default (e.g., `%USERPROFILE%\.config\envscribe\manifest.json`).
  - If a flag is passed explicitly, NEVER block execution with interactive prompts.
- **CLI-First for Manifest Mutations (Agent-Friendly):**
  - Every regular mutation of `manifest.json` must have a dedicated CLI command supporting `-DryRun` and automatic backups. Direct JSON editing by AI agents is a last resort, as CLI commands are deterministic and avoid search/replace overhead.
- **Batch Inputs for List Operations:**
  - Commands operating on homogeneous lists (`set-link`, `add-path`, `remove-path`, `add-ignore`, `remove-ignore`) should accept `[string[]]` arrays so multiple entries can be processed in a single invocation.
- **Structured CLI Help & Skill Sync:**
  - Define CLI usage output via structured command metadata arrays with dynamic `PadRight` column alignment (never hardcode manual spacing in here-strings).
  - Whenever a new CLI command or flag is added, manually update `skills/envscribe/SKILL.md` with concise, token-efficient usage syntax.
- **Agent-First Naming & Skill Clarity:**
  - Choose idiomatic command/flag names and explicit data-flow notation (`OS -> Manifest`, `Manifest -> OS`) that align with standard LLM priors (`git`, `terraform`, `chezmoi`), keeping `skills/envscribe/SKILL.md` maximally concise without redundant tutorials or examples. When designing or modifying any feature, verify from an AI agent's perspective that the skill alone clearly communicates how to invoke the CLI and what behavior to expect.
- **Terminal Color Semantics:**
  - `Yellow`: Section headers (`=== ENVSCRIBE ... ===`) and actionable hints.
  - `Cyan`: Subsections (`[1]`, `[2]`) and manifest save confirmations.
  - `Green`: `[OK]`, created, or synced items.
  - `DarkYellow`: Non-fatal warnings (`[WARN]`, `[STALE]`).
  - `Red`: Errors, `[DRIFT]`, `[MISSING]`, `[CONFLICT]`, `[BLOCKED]`.
  - `Gray` / `DarkGray`: Group labels (`[TOOL]`, `[CACHE]`) and metadata (avoid bright `White`).

## 3. PowerShell Standards (`drivers/win/`)
- **Compatibility:** Must run cleanly on both **Windows PowerShell 5.1** and **PowerShell 7+** with zero external module dependencies.
- **Strict Binding:** Always use `[CmdletBinding()]` on public script entry points (`install.ps1`, `uninstall.ps1`, `envscribe.ps1`) so typos in flags fail fast.
- **Encoding & Language:** All public code, CLI output, and docs must be in English and saved as **UTF-8 without BOM**.
- **Testing:** Every new parsing, path-contraction, or filesystem helper must have a corresponding Pester test in `drivers/win/tests/Envscribe.Tests.ps1`.

## 4. Git & Commit Conventions
- **Atomic & Conventional Commits:** Keep unrelated changes (documentation, individual CLI commands, bug fixes) in separate atomic commits using Conventional Commits (`feat:`, `fix:`, `docs:`, `test:`, `chore:`) to simplify review and rollback.