# ADR 0002: Transport and Tempo Control Surfaces for Logic Pro

- **Status:** Accepted
- **Date:** 2026-11-30
- **Council Panel:** Claude Opus 5.5 (`claudeAgent_claude_proxy`), GPT 6.2 Sol (`codex_codex_proxy`), GLM 5.3 (`opencode`)

## Context

FaderRelay needs local MCP tools to control Logic Pro transport (`play`, `stop`, `record`, `locate` to SMPTE/time or bar/beat) and read/set project tempo (`tempo_get`, `tempo_set`). Because Logic Pro offers no public project automation API, we evaluated native macOS and MIDI surfaces against four requirements:

1. **Zero unsolicited permission friction:** CoreMIDI virtual endpoints require no macOS TCC grants (Accessibility, Automation, or Input Monitoring).
2. **Honest readback:** Tools must distinguish between a command accepted by CoreMIDI (`dispatched`) and a state change confirmed by Logic Pro (`confirmed`).
3. **Pure-Swift testability:** All wire codecs and state machines live in `FaderRelayCore` and run on Ubuntu Linux Swift 6.2 CI; only thin CoreMIDI endpoint bridging lives in `FaderRelayMac`.
4. **Clean separation from future Accessibility work:** ADR 0001 deferred macOS TCC attribution analysis to a dedicated spike before coupling core functionality to `AXUIElement`.

## Prior Art Studied

All four projects below are MIT-licensed. We studied their architecture and documented field findings without copying code:

- [MongLong0214/logic-pro-mcp](https://github.com/MongLong0214/logic-pro-mcp) (Swift, MIT): Uses Mackie Control (`0x14`) over modern CoreMIDI `MIDISourceCreateWithProtocol` / `MIDIDestinationCreateWithProtocol` (`._1_0`) for transport and mixer feedback, paired with Accessibility (`AXUIElement`) for tempo and fail-closed verification. Documented two critical field findings: (a) treating CoreMIDI `MIDIEventList` UMP words as raw MIDI 1.0 bytes drops MCU feedback, (b) Logic Pro does not always emit a discrete handshake response, and (c) `set_tempo` via UI typing can be silently refused by a modal dialog unless verified against committed state.
- [koltyj/logic-pro-mcp](https://github.com/koltyj/logic-pro-mcp) (Swift, MIT): Combines CoreMIDI/MMC (`F0 7F 7F 06 44 ...` locate), OSC, Accessibility, `CGEvent`, and AppleScript with explicit unverified vs. confirmed status semantics. Falls back to keyboard/UI automation for bar/beat locate because MIDI lacks an absolute musical locate message.
- [rosasynthesiz/logic-pro-mcp](https://github.com/rosasynthesiz/logic-pro-mcp) (Python, MIT): Drives Logic Pro over Mackie Control virtual CoreMIDI ports, MMC, OSC, Accessibility, and key commands, enforcing a `confirmed | uncertain | failed` contract based on display/state readback.
- [ahujasid/ableton-mcp](https://github.com/ahujasid/ableton-mcp) (Python, MIT): Uses Ableton Live's internal Python Remote Script API (`self._song.tempo = ...`), highlighting the architectural contrast with Logic Pro where no equivalent project API exists.

## Decision

### 1. Primary Transport Surface: Mackie Control Universal (MCU) over Local Virtual CoreMIDI

Adopt **Mackie Control Universal (`0x14`)**—with decoder compatibility for legacy Emagic Logic Control (`0x10`)—over a dedicated local virtual CoreMIDI endpoint pair (`FaderRelay MCU`). **Reject HUI.**

- **Buttons & LED feedback:** Transport commands send MIDI Channel 1 (`0x90`) Note On (`0x7F`) followed immediately by release (`0x90 nn 0x00`) to prevent Logic Pro key-repeat behavior:
  - Cycle `0x56`, Drop `0x57`, Replace `0x58`, Click `0x59`, Solo `0x5A`, Rewind `0x5B`, Fast Forward `0x5C`, Stop `0x5D`, Play `0x5E`, Record `0x5F`, SMPTE/Beats toggle `0x35`.
  - Inbound LED feedback on `0x90 nn vv` (and `0x80 nn vv` treated as off) is modeled as a three-state enum (`off = 0x00`, `flashing = 0x01`, `on = 0x7F` / `>= 0x40`), never collapsed to a boolean.
- **7-segment position display:** Decode inbound CC `0x40`–`0x49` as the 10-digit timecode/BBT display ordered right-to-left (`0x40` rightmost, `0x49` leftmost), and CC `0x4A`–`0x4B` as the separate 2-digit assignment display. Accept both MIDI channel 1 (`0xB0`) and channel 16 (`0xBF`) on decode to tolerate DAW host variance; encode on `0xB0`. Bit 6 (`0x40`) is the decimal dot; lower 6 bits `x = vv & 0x3F` decode to ASCII `x < 0x20 ? x + 0x40 : x`. Mode LEDs are Note `0x71` (SMPTE), `0x72` (Beats), and `0x73` (Rude Solo). Legacy Logic Control bulk display SysEx (`F0 00 00 66 <id> 10 <bytes> F7`) is also accepted by the decoder.
- **SysEx handshake and binding:** Implement the full MCU SysEx handshake responder (`00` Device Query, `01` Host Connection Query `<serial:7> <challenge:4>`, `02` Host Connection Reply `<serial:7> <response:4>`, `03` Confirmation `<serial:7>`, `04` Error `<serial:7>`, `13 00` Firmware Version Request, `14 <version:5>` Version Reply) with the hardware-verified challenge-response transform:
  - `r0 = 0x7F & (c0 + (c1 ^ 0x0A) - c3)`
  - `r1 = 0x7F & ((c2 >> 4) ^ (c0 + c3))`
  - `r2 = 0x7F & ((c3 - (c2 << 2)) ^ (c0 | c1))`
  - `r3 = 0x7F & (c1 - c2 + (0xF0 ^ (c3 << 4)))`
  - **Liveness & handshake policy:** FaderRelay announces a Host Connection Query on startup (`announceOnStart`) and answers inbound Device Queries (`0x00`). Replies (`0x02`) matching the configured serial and hardware-verified challenge response are confirmed with `0x03` (`handshakeConfirmed = true` only after the send succeeds); invalid responses emit `0x04` Error. Because prior art observed Logic Pro sometimes omitting discrete handshake replies, FaderRelay also treats any well-formed inbound MCU frame (SysEx, LED note, or display CC) as proof that Logic Pro is bound.

### 2. SMPTE Locate and Bar/Beat Locate

MCU has no absolute playhead locate message. Publish a second local virtual CoreMIDI source (`FaderRelay Sync`) dedicated to synchronization messages so Logic Pro's control-surface layer does not intercept sync input on the MCU-assigned port.

- **SMPTE locate:** Implement byte-exact codecs for **both** **MTC Full Frame** (`F0 7F <devID> 01 01 <hr> <mn> <sc> <fr> F7`) and **MMC Locate [Target]** (`F0 7F <devID> 06 44 06 01 <hr> <mn> <sc> <fr> <sf> F7`), packing frame-rate bits (`0` = 24, `1` = 25, `2` = 29.97 drop-frame, `3` = 30 non-drop) into `hr` bits `[6:5]` and validating drop-frame labels. Default `transport_locate` (SMPTE) to **MTC Full Frame**—which [Apple's Logic Pro MIDI Synchronization guide](https://support.apple.com/guide/logicpro/midi-project-settings-lgcp72142361/mac) explicitly documents under *Listen to MIDI Machine Control (MMC) Input* for snapping the playhead—while allowing `protocol: "mmc"` for MMC-first configurations and live qualification.
- **Bar/beat locate:** Fail closed with `unsupported`. Converting bar/beat coordinates to SMPTE is invalid whenever a project contains tempo or meter changes. Absolute musical locate requires a future Accessibility / Go-To-Position adapter.

### 3. Project Tempo (`tempo_get` / `tempo_set`)

Neither MCU, HUI, nor MMC exposes a protocol command to read or write Logic Pro's project tempo (and Logic Pro does not slave project tempo to incoming MIDI Clock).

- Expose `tempo_get` and `tempo_set` MCP tool schemas in `FaderRelayCore` backed by an injectable `TempoService` protocol.
- In this CoreMIDI-only milestone, wire `UnsupportedMIDITempoService`, which validates BPM bounds (`5.0`–`999.0`) and fails closed with a structured `unsupported` error explaining that tempo control requires a future Accessibility (`AXUIElement`) adapter (ADR 0003, after ADR 0001's TCC attribution spike).

### 4. CoreMIDI API in `FaderRelayMac`

Use modern CoreMIDI **`MIDISourceCreateWithProtocol`** and **`MIDIDestinationCreateWithProtocol`** with **`._1_0`** (`kMIDIProtocol_1_0`), `MIDIEventList`, and `MIDIReceivedEventList`.

- Place the **UMP (Universal MIDI Packet) MIDI 1.0 codec**—Channel Voice type `0x2` and SysEx7 type `0x3` (6-byte chunking with Complete/Start/Continue/End statuses `0/1/2/3`, stripping `F0`/`F7` on encode and restoring them on reassembly)—directly in `FaderRelayCore` so Ubuntu Linux CI tests the entire packet framing layer.
- Keep `FaderRelayMac` minimal: allocate bounded `MIDIEventList` buffers via a typed helper (explicitly passing buffer byte capacity to `MIDIEventListAdd`), copy `UInt32` words out of CoreMIDI's realtime receive callback immediately, and stream decoded `MIDIFrame`s into `TransportController` via `AsyncStream`.
- Assign deterministic `kMIDIPropertyUniqueID` values to production endpoints so Logic Pro preserves Control Surface bindings across restarts; mark test endpoints `kMIDIPropertyPrivate` with UUID-suffixed names.

### 5. MCP Tool Schemas and Honest Confirmation Contract

Keep `faderrelay_ping` and register:

| Tool | Surface | Annotations |
| --- | --- | --- |
| `transport_play` | MCU Note `0x5E` | `idempotentHint: true`, `destructiveHint: false` |
| `transport_stop` | MCU Note `0x5D` (with double-Stop guard) | `idempotentHint: false`, `destructiveHint: false` |
| `transport_record` | MCU Note `0x5F` (surfaces Replace warning) | `idempotentHint: false`, `destructiveHint: true` |
| `transport_locate` | MTC Full Frame (default) / MMC Locate; bar/beat `unsupported` | `idempotentHint: true`, `destructiveHint: false` |
| `transport_state` | Cached MCU LEDs + 7-segment display + age | `readOnlyHint: true` |
| `tempo_get` | `TempoService` (`unsupported` on MIDI backend) | `readOnlyHint: true` |
| `tempo_set` | `TempoService` (validates `5...999`, `unsupported` on MIDI backend) | `idempotentHint: true`, `destructiveHint: false` |

Every successful transport response reports an explicit status:
- `confirmed`: fresh MCU feedback received after dispatch matched the requested state.
- `already_in_state`: fresh cached MCU feedback confirmed the target state (used by `transport_stop` unless `force: true`, preventing a second Stop from jumping Logic Pro's playhead to bar 1).
- `dispatched`: CoreMIDI accepted the message, but no confirming feedback arrived within the timeout window (or the protocol has no echo path, such as MTC/MMC when Logic is in Beats display mode).

Errors return `isError: true` with machine-readable codes (`invalid_argument`, `unsupported`, `transport_unavailable`, `cancelled`, `send_failed`) and `dispatched: false` whenever nothing was sent.

## Alternatives Considered

- **HUI:** Rejected 3-0. Pro Tools-era zone/port multiplexing adds complexity, has weaker Logic Pro support, and maps keypad controls to markers. Its only advantage—a 1-second ping keepalive—does not justify carrying a second control-surface protocol.
- **MMC-only transport:** Rejected 3-0. MMC requires per-project *Listen to MMC Input* opt-in, provides no LED or display feedback, and was observed in prior art returning silent no-ops while Logic Pro stayed stopped.
- **Legacy `MIDIPacketList` CoreMIDI API:** Soft-deprecated (`API_TO_BE_DEPRECATED`) on macOS 14+. Empirical testing on macOS confirmed cross-protocol delivery between `._1_0` UMP virtual endpoints and legacy MIDI 1.0 peers is byte-exact, while keeping UMP codecs in `FaderRelayCore` maximizes Linux CI test coverage.
- **OSC / Logic Lua control surfaces:** Deferred to later ADRs. OSC requires network/Bonjour advertisement outside our local CoreMIDI-only scope, and undocumented Logic Lua APIs carry higher version-drift risk.

## Council Votes, Dissent, and Open Risks

| Topic | Claude Opus 5.5 | GPT 6.2 Sol | GLM 5.3 | Outcome |
| --- | --- | --- | --- | --- |
| Primary transport | MCU (`0x14`), reject HUI | MCU (`0x14`), reject HUI | MCU (`0x14`), reject HUI | **MCU (`0x14`)** (3-0) |
| CoreMIDI API | `WithProtocol` (`._1_0`, UMP in Core) | `WithProtocol` (`._1_0`, UMP in Mac/Core) | `WithProtocol` (`._1_0`, empirically verified) | **`WithProtocol` (`._1_0`) + UMP in Core** (3-0) |
| Bar/beat locate | `unsupported` in Job 2 | `unsupported` in Job 2 | `unsupported` in Job 2 | **`unsupported` fail-closed** (3-0) |
| SMPTE locate wire | MMC Locate (separate port) | MTC Full Frame (Apple docs) | MMC Locate | **Both codecs; MTC default, `protocol: "mmc"` opt-in** |
| Tempo in Job 2 | AX gated on `AXIsProcessTrusted` (dissented: defer if TCC spike pending) | `unsupported` on MIDI backend (defer AX) | AX fail-closed with TCC guide | **`TempoService` seam + `unsupported` until ADR 0003** |

### Recorded Dissent and Risks to Qualify Live

1. **MTC Full Frame vs. MMC Locate (GPT 6.2 Sol vs. Claude Opus 5.5 & GLM 5.3):** Apple's Logic Pro synchronization guide documents MTC Full Frame for incoming locate and lists Play/Deferred Play/Stop for MMC, while prior art (`koltyj/logic-pro-mcp`, `rosasynthesiz/logic-pro-mcp`) uses MMC Locate (`0x44`). Shipping both codecs behind an explicit `protocol` parameter avoids guesswork and lets a live Logic Pro capture pin the exact behavior on Logic 12/13.
2. **Tempo Accessibility deferral (GLM 5.3 & Claude Opus 5.5 vs. GPT 6.2 Sol):** Deferring `AXTempoSurface` keeps Job 2 completely free of TCC Accessibility coupling until ADR 0001's TCC attribution spike completes, at the cost of `tempo_get`/`tempo_set` returning `unsupported` until ADR 0003 lands.
3. **MCU lacks a keepalive ping (Claude Opus 5.5):** When Logic Pro is stopped and idle, MCU emits no traffic. `surfaceBound` therefore represents "inbound MCU traffic observed in this session" paired with `lastFeedbackAgeMs`, rather than continuous liveness.
4. **Live Logic Pro trace still required (all three delegates):** Items verified against specs and loopback—including Logic's exact model ID (`0x14` vs `0x10`), display CC channel (`0xB0` vs `0xBF`), SMPTE vs. Beats digit grouping, handshake response behavior, and MTC vs. MMC locate—must be pinned in an opt-in live capture (`FADERRELAY_LIVE_LOGIC_TESTS=1`) against a scratch Logic Pro project.

## Consequences

- `FaderRelayCore` gains pure, Linux-tested `MIDIMessage`/`UMPCodec`, `MCUProtocol`, `TimecodeLocateProtocol`, `TransportSession`, and `TempoService` modules plus 7 new MCP tools in `FaderRelayServerFactory`.
- `FaderRelayMac` gains `CoreMIDITransportPort` publishing local virtual CoreMIDI endpoints (`FaderRelay MCU` and `FaderRelay Sync`) with macOS loopback integration tests.
- `faderrelay` wires `CoreMIDITransportPort` automatically on macOS and cleans up virtual endpoints on shutdown.
- Follow-up ADR 0003 will design the opt-in Accessibility (`AXUIElement`) adapter for tempo read/write and bar/beat locate after the TCC attribution spike.
