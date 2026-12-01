# Contributing to FaderRelay

Thank you for contributing to FaderRelay.

## Code of Conduct

This project follows the [Contributor Covenant 2.1](CODE_OF_CONDUCT.md). By participating, you agree to uphold it.

## Developer Certificate of Origin (DCO)

Every commit must include a `Signed-off-by` trailer certifying that you have the right to submit the contribution under the project's [MIT License](LICENSE), in accordance with the [Developer Certificate of Origin (DCO 1.1)](https://developercertificate.org/).

Sign off commits automatically with `-s`:

```bash
git commit -s -m "feat: add virtual MIDI endpoint discovery"
```

If a pull request fails the DCO check because earlier commits are missing a sign-off, rewrite the branch history locally and push:

```bash
git rebase --signoff origin/main
git push --force-with-lease
```

## Conventional Commits

Commit subjects and pull request titles must follow [Conventional Commits](https://www.conventionalcommits.org/):

- `feat:` — new user-facing capability
- `fix:` — bug fix
- `docs:` — documentation or ADR updates
- `chore:` — maintenance, dependencies, tooling
- `ci:` — CI/CD workflow changes
- `refactor:` — code restructuring without behavior change
- `test:` — adding or updating tests

Example:

```text
feat(core): register transport status tool
```

## Development Workflow

### Prerequisites

- macOS 14+ with Swift 6.1+ (Xcode 16.4+) for native macOS adapters
- Linux with Swift 6.1+ can build and test `FaderRelayCore`

### Common Commands

```bash
swift build
swift test
swift format --in-place --recursive Sources Tests Package.swift
swift format lint --strict --recursive Sources Tests Package.swift
```

### Safe Logic Pro Testing

- Never test experimental automation against real or production Logic Pro projects. Use dedicated scratch or duplicate projects.
- Do not commit personal filesystem paths, tokens, or credentials. CI runs `gitleaks` on every pull request.
- Never attempt to programmatically bypass or auto-click macOS TCC permission dialogs (Accessibility, Automation, Input Monitoring).

## Pull Requests

1. Keep pull requests focused on a single topic.
2. Add or update unit tests in `Tests/FaderRelayCoreTests` (and macOS adapter tests in `Tests/FaderRelayMacTests` where applicable).
3. For new control surfaces or major architecture changes, add an ADR under `docs/adr/`.
4. Ensure `swift format lint --strict` and `swift test` pass locally before opening the PR.
