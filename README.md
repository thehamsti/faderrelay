<p align="left">
  <img src="assets/icon.svg" width="56" height="56" alt="FaderRelay icon">
</p>

# FaderRelay

[![CI](https://github.com/thehamsti/faderrelay/actions/workflows/ci.yml/badge.svg)](https://github.com/thehamsti/faderrelay/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A local [Model Context Protocol](https://modelcontextprotocol.io) (MCP) server for macOS that lets AI agents inspect, play, edit, and drive Logic Pro.

> **Disclaimer:** Not affiliated with or endorsed by Apple Inc. Logic Pro is a trademark of Apple Inc.

## Status

FaderRelay is in early bootstrap. The repository currently ships the open-source skeleton, CI/release plumbing, architectural decisions, and a minimal working MCP server stub (`faderrelay_ping`) built in Swift 6. Control-surface adapters (CoreMIDI, AX, OSC, etc.) will be designed via ADRs in [`docs/adr/`](docs/adr/).

## Demo

> _Demo recording coming soon: end-to-end transport, track, and mixer control driving a scratch Logic Pro session from an MCP client._

## Architecture

Logic Pro has no public project API and Audio Units run inside a sandbox. FaderRelay runs locally as a native macOS Swift executable bridging an MCP client (`stdio`, with optional loopback-only Streamable HTTP planned) to modular macOS control adapters.

```mermaid
flowchart LR
    Client["MCP Client (Claude, Cursor, etc.)"]
    Server["faderrelay CLI (stdio / planned loopback HTTP)"]
    Core["FaderRelayCore (MCP tools, codecs, state)"]
    Mac["FaderRelayMac (macOS adapters — TBD via ADRs)"]
    Logic["Logic Pro (macOS)"]

    Client <-->|"JSON-RPC (stdio / localhost)"| Server
    Server --> Core
    Core --> Mac
    Mac <-->|"CoreMIDI MCU/HUI · OSC · AXUIElement · CGEvent · Lua/Scripter"| Logic
```

### Package Layout

- `Sources/FaderRelayCore` — pure Swift library (no Apple frameworks): MCP server wiring, tool definitions, protocol codecs, and session state. Builds and tests on Linux and macOS.
- `Sources/FaderRelayMac` — macOS-only adapter boundary (`#if os(macOS)`).
- `Sources/faderrelay` — executable entry point hosting `StdioTransport`.

## Quickstart

### Requirements

- macOS 14+ (Sonoma or later) for native Logic Pro adapters (core library also builds on Linux for CI)
- Swift 6.2+ (Xcode 26+ or Swift 6.2 toolchain)

### Build and Test

```bash
git clone https://github.com/thehamsti/faderrelay.git
cd faderrelay
swift build
swift test
```

### Run Locally

```bash
swift run faderrelay --version
swift run faderrelay
```

### Example MCP Client Configuration

After building a release binary (`swift build -c release`), point your MCP client at `.build/release/faderrelay`:

```json
{
  "mcpServers": {
    "faderrelay": {
      "command": "/path/to/faderrelay/.build/release/faderrelay"
    }
  }
}
```

## Safety and Permissions

- **Local only:** FaderRelay binds only to stdio (and loopback `127.0.0.1` when optional HTTP mode is added) and local virtual CoreMIDI ports. It never exposes a network listener beyond localhost.
- **Explicit macOS permissions:** Any required Accessibility, Automation, or Input Monitoring grants are always granted manually by the user in System Settings.
- **Safe testing:** Never run experimental automation against production sessions—test on duplicate or scratch projects.

## Prior Art and Acknowledgements

FaderRelay studies and builds on ideas pioneered by the open-source DAW MCP community. Each project below is MIT-licensed and credited here with respect for its authors:

| Project | Language | License | Notes |
| --- | --- | --- | --- |
| [MongLong0214/logic-pro-mcp](https://github.com/MongLong0214/logic-pro-mcp) | Swift | MIT | Stateful, fail-closed Logic Pro control and live project readback |
| [koltyj/logic-pro-mcp](https://github.com/koltyj/logic-pro-mcp) | Swift | MIT | Bidirectional, stateful control across 5 native macOS channels |
| [rosasynthesiz/logic-pro-mcp](https://github.com/rosasynthesiz/logic-pro-mcp) | Python | MIT | Transport, tracks, mixer, plug-ins, loudness, and bounce/stems workflows |
| [ahujasid/ableton-mcp](https://github.com/ahujasid/ableton-mcp) | Python | MIT | Architecture reference for LLM-driven DAW MCP servers |

## Architecture Decisions

- [Decision 0001: Project Name, License, and DCO](docs/decisions/0001-name-license-dco.md)
- [ADR 0001: Pure Swift Runtime](docs/adr/0001-swift-runtime.md)

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md). All commits require a [Developer Certificate of Origin](https://developercertificate.org/) sign-off (`git commit -s`) and follow [Conventional Commits](https://www.conventionalcommits.org/).

## Security

See [SECURITY.md](SECURITY.md) for reporting security vulnerabilities and our local-only threat model.

## License

[MIT](LICENSE) © 2026 John Cummings
