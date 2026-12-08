# Contributing to Envscribe

Thank you for your interest in **Envscribe**!

## Development Workflow
1. Fork and clone the repository.
2. Read the architectural and CLI rules in [`spec/DESIGN_GUIDELINES.md`](spec/DESIGN_GUIDELINES.md) and [`spec/DEVDRIVE_STANDARD.md`](spec/DEVDRIVE_STANDARD.md).
3. Run the unit test suite before and after your changes:
   ```powershell
   Invoke-Pester .\drivers\win\tests\Envscribe.Tests.ps1
   ```
4. Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `chore:`, `test:`).