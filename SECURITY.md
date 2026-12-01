# Security Policy

## Supported Versions

FaderRelay is in pre-1.0 development. Security fixes are applied to the `main` branch and the latest tagged release.

## Reporting a Vulnerability

Please **do not** open public GitHub issues for security vulnerabilities.

Instead, report vulnerabilities privately through [GitHub Security Advisories](https://github.com/thehamsti/faderrelay/security/advisories/new) on this repository. Include:

- Affected version or commit SHA
- macOS version and MCP client involved
- Reproduction steps and impact assessment

We aim to acknowledge reports within 72 hours.

## Threat Model and Security Boundaries

FaderRelay is designed strictly as a **local** macOS developer and studio tool:

- **No remote network exposure:** The default transport is `stdio`. Any future HTTP transport must bind strictly to loopback (`127.0.0.1` / `::1`) with `Origin` validation and local authentication.
- **Local MIDI only:** MIDI surfaces use local virtual CoreMIDI endpoints only.
- **Explicit macOS TCC permissions:** FaderRelay never bypasses macOS privacy controls. Accessibility, Automation, and Input Monitoring grants remain under explicit user control in System Settings.
- **No secret persistence:** Do not commit credentials, tokens, or personal host paths. Pull requests are scanned with `gitleaks` in CI.
