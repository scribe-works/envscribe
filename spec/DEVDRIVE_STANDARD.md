# ScribeWorks DevDrive Architecture Standard (v1.1)

## 1. Core Principle: Segregation of Duties
The filesystem is partitioned into high-throughput/disposable developer assets (`DevDrive`), stateful OS/user identity assets (`System`), and isolated user backups (`Vault`).

## 2. Directory Taxonomy & Decision Matrix

| Zone | Typical Location | Semantics & Lifecycle | Backup Policy |
| :--- | :--- | :--- | :--- |
| **System (OS)** | `C:\` | OS kernel, GUI binaries (`Program Files`), auth tokens, credentials, browser profiles, app state (`settings.json`, DBs). | OS-level / Selective |
| **Tools** | `<DevDrive>\Tools` | **Executable runtimes, SDKs, CLI binaries, global package prefixes (`npm-global`, `bun`, `pipx`), inference engines, LLM weights, WSL images.** | Reproducible via Manifest |
| **Cache** | `<DevDrive>\Cache` | **Disposable, regenerable artifacts:** package stores (`pnpm-store`, `pip`, `cargo`), build caches (`node-gyp`), downloaded firmware, HuggingFace/XDG caches. | None (Safe to wipe) |
| **Projects** | `<DevDrive>\Projects` | Source code repositories, CAD/hardware workspaces. | Git / Remote |
| **Temp** | `<DevDrive>\Temp` | Transient session scratchpad (`TEMP`/`TMP`). *(Note: Recommended only when DevDrive is a permanently mounted physical NVMe partition, not a late-mounting VHDX.)* | None (Wipe anytime) |
| **Symbols** | `<DevDrive>\Symbols` | Debug symbols (`.pdb`). | None |
| **Vault** | `<VaultDrive>\...` | Isolated user backups (e.g., `iPhoneBackup`) decoupled from DevDrive experiments. | Dedicated Vault |

## 3. Integration Hierarchy (Onboarding New Software)
1. **Native Env Vars (Highest Priority):** Configure `*_CACHE_DIR`, `*_HOME`, `*_PREFIX` if supported.
2. **Global Config / UI Settings:** Set storage paths in tool config (e.g., `pnpm config set`).
3. **Directory Junction (Fallback):** Redirect hardcoded leaf cache/tool folders from `System` to `DevDrive` or `Vault`.
   - **NEVER** symlink vendor root directories in `AppData` (e.g., `AppData\Local\Apple` or `Microsoft`). Target leaf folders only.
   - **UWP / AppContainer Note:** Store-installed apps may require `ALL APPLICATION PACKAGES` read/write ACLs on the target directory when redirected across volumes.