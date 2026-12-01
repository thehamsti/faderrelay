<p align="left">
  <img src="assets/icon.svg" width="56" height="56" alt="FaderRelay icon">
</p>

# FaderRelay

[![CI](https://github.com/thehamsti/faderrelay/actions/workflows/ci.yml/badge.svg)](https://github.com/thehamsti/faderrelay/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A local [Model Context Protocol](https://modelcontextprotocol.io) (MCP) server for macOS that lets AI agents inspect, play, edit, and drive Logic Pro.

> **Disclaimer:** Not affiliated with or endorsed by Apple Inc. Logic Pro is a trademark of Apple Inc.

## Status

FaderRelay ships a native Swift 6 MCP server with local virtual CoreMIDI Mackie Control Universal (MCU) and MTC/MMC sync transport support (`transport_play`, `transport_stop`, `transport_record`, `transport_locate`, `transport_state`), plus fail-closed `tempo_get` / `tempo_set` schemas ahead of the Accessibility adapter planned in ADR 0003. Architectural decisions live in [`docs/adr/`](docs/adr/).

## Demo

> _Demo recording coming soon: end-to-end transport, track, and mixer control driving a scratch Logic Pro session from an MCP client._

## Architecture

Logic Pro has no public project API and Audio Units run inside a sandbox. FaderRelay runs locally as a native macOS Swift executable bridging an MCP client (`stdio`, with optional loopback-only Streamable HTTP planned) to modular macOS control adapters.

```mermaid
flowchart LR
    Client["MCP Client (Claude, Cursor, etc.)"]
    Server["faderrelay CLI (stdio / planned loopback HTTP)"]
    Core["FaderRelayCore (MCP tools, MCU/UMP/MTC/MMC codecs, state)"]
    Mac["FaderRelayMac (CoreMIDI virtual endpoints, future AX adapters)"]
    Logic["Logic Pro (macOS)"]

    Client <-->|"JSON-RPC (stdio / localhost)"| Server
    Server --> Core
    Core --> Mac
    Mac <-->|"CoreMIDI Virtual Ports (FaderRelay MCU & FaderRelay Sync)"| Logic
```

### Package Layout

- `Sources/FaderRelayCore` — pure Swift library (no Apple frameworks): MCP server wiring, tool schemas, MIDI 1.0/UMP, Mackie Control (MCU), MTC Full Frame, and MMC Locate codecs, plus the `TransportController` state machine. Builds and tests on Linux and macOS.
- `Sources/FaderRelayMac` — macOS-only adapter layer (`#if os(macOS)`): modern CoreMIDI (`MIDISourceCreateWithProtocol` / `MIDIDestinationCreateWithProtocol`, `._1_0`) publishing local virtual `FaderRelay MCU` and `FaderRelay Sync` endpoints.
- `Sources/faderrelay` — executable entry point hosting `StdioTransport` wired to `CoreMIDITransportPort` on macOS.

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

## Logic Pro Control Surface Setup

FaderRelay publishes two local virtual CoreMIDI ports while running:

- **`FaderRelay MCU`** (virtual source + destination): Mackie Control Universal transport buttons, SysEx handshake, LED feedback, and 7-segment display readback.
- **`FaderRelay Sync`** (virtual source): dedicated synchronization output for SMPTE locate (`MTC Full Frame` / `MMC Locate`).

No macOS Accessibility, Automation, or Input Monitoring permissions are required for CoreMIDI transport control.

### 1. Register FaderRelay as a Mackie Control Surface

1. Start `faderrelay` (directly or via your MCP client) so the virtual CoreMIDI ports exist.
2. Open a **duplicate or scratch** Logic Pro project.
3. In Logic Pro, open **Logic Pro > Control Surfaces > Setup…**.
4. In the Control Surface Setup window, choose **New > Install…**.
5. Select **Mackie Designs > Mackie Control > Mackie Control** and click **Add**.
6. Click the newly added Mackie Control icon in the Setup window and set its ports in the inspector on the left:
   - **Output Port:** `FaderRelay MCU`
   - **Input Port:** `FaderRelay MCU`
7. Close the Setup window. Logic Pro remembers the binding by endpoint identity across restarts.

### 2. Optional: Enable Incoming SMPTE Locate (MTC Full Frame / MMC)

To allow `transport_locate` (SMPTE) to snap Logic Pro's playhead:

1. In your scratch Logic Pro project, open **File > Project Settings > Synchronization…**.
2. Open the **MIDI** tab.
3. Enable **Listen to MIDI Machine Control (MMC) Input** (in Logic Pro, this enables incoming MMC commands and MTC Full Frame locate messages).
4. Check the project frame rate under **File > Project Settings > Synchronization > General** and pass the corresponding `frame_rate` enum (`"24"`, `"25"`, `"29.97df"`, or `"30"`) to `transport_locate`.

### Manual Verification Checklist (Scratch Project Only)

> **Important:** Always run manual tests against a dedicated scratch or duplicate project—never against real sessions.

- [ ] Launch `faderrelay` and confirm `FaderRelay MCU` and `FaderRelay Sync` appear in Logic Pro's Control Surface port dropdowns.
- [ ] Call `faderrelay_ping` and confirm `status: "ok"`.
- [ ] Call `transport_state` and verify `endpoints` lists `FaderRelay MCU` and `FaderRelay Sync`.
- [ ] Call `transport_play`: verify Logic Pro starts playback and the response reports `status: "confirmed"` with `observed.playLED: "on"`.
- [ ] Call `transport_stop`: verify Logic Pro stops playback (`status: "confirmed"`, `observed.stopLED: "on"`).
- [ ] Call `transport_stop` a second time without `force`: verify FaderRelay returns `status: "already_in_state"` (`dispatched: false`) and does not jump the playhead to bar 1.
- [ ] Call `transport_locate` with `{"smpte": "01:00:10:00", "frame_rate": "25"}` (matching your project frame rate and SMPTE start offset): verify Logic Pro's playhead moves to `01:00:10:00`.
- [ ] Call `transport_record` on an armed scratch track (with Replace mode off): verify Logic Pro enters record and returns `status: "confirmed"`, then call `transport_stop`.
- [ ] Call `tempo_get` and `tempo_set` (`{"bpm": 120}`): verify both return structured `status: "unsupported"` (`midi_tempo_unsupported`), and `tempo_set` with `{"bpm": 2000}` returns `invalid_argument`.

## MCP Tools

| Tool | Behavior |
| --- | --- |
| `faderrelay_ping` | Health check returning server name, version, and optional echo |
| `transport_play` | Sends MCU Play (`0x5E` press+release); confirms via MCU Play LED readback |
| `transport_stop` | Sends MCU Stop (`0x5D`); skips duplicate Stop when already confirmed stopped unless `force: true` |
| `transport_record` | Sends MCU Record (`0x5F`); warns when Replace mode LED is active |
| `transport_locate` | Sends MTC Full Frame (default) or MMC Locate (`protocol: "mmc"`) for SMPTE; fails closed (`unsupported`) for `bar`/`beat` |
| `transport_state` | Returns observed MCU binding, LED states (`off`/`flashing`/`on`), 7-segment display mode/text, and feedback age |
| `tempo_get` | Fails closed (`unsupported`) on the CoreMIDI-only backend; Accessibility adapter planned in ADR 0003 |
| `tempo_set` | Validates `5.0...999.0` BPM then fails closed (`unsupported`) on the CoreMIDI-only backend |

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
- [ADR 0002: Transport and Tempo Control Surfaces](docs/adr/0002-transport-midi-surface.md)

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md). All commits require a [Developer Certificate of Origin](https://developercertificate.org/) sign-off (`git commit -s`) and follow [Conventional Commits](https://www.conventionalcommits.org/).

## Security

See [SECURITY.md](SECURITY.md) for reporting security vulnerabilities and our local-only threat model.

## License

[MIT](LICENSE) © 2026 John Cummings
