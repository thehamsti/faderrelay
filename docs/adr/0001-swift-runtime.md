# ADR 0001: Pure Swift Runtime for FaderRelay

- **Status:** Accepted
- **Date:** 2026-11-30
- **Council Panel:** Claude Opus 5.5 (`claudeAgent_claude_proxy`), GPT 6.2 Sol (`codex_codex_proxy`), GLM 5.3 (`opencode`)

## Context

FaderRelay is a local MCP server (stdio by default, plus optional loopback HTTP) running on macOS to drive Logic Pro. Because Logic Pro exposes no public project scripting API and Audio Units are sandboxed, control relies on native macOS surfaces (to be selected in subsequent ADRs): CoreMIDI virtual endpoints (Mackie Control / HUI), OSC, Logic Lua control-surface scripts, `CGEvent` key commands, macOS Accessibility (`AXUIElement`), AppleScript/JXA, and Scripter MIDI FX.

We evaluated four runtime architectures:
1. **Pure Swift** (single native executable via SwiftPM and `modelcontextprotocol/swift-sdk`)
2. **TypeScript** (Node.js or Bun)
3. **Python** (`mcp` / FastMCP + PyObjC)
4. **Hybrid** (TypeScript or Python MCP server + native Swift macOS helper binary)

## Decision

Build FaderRelay in **Pure Swift (Swift 6, SwiftPM, `.macOS(.v14)`)** using the official [`modelcontextprotocol/swift-sdk`](https://github.com/modelcontextprotocol/swift-sdk) (pinned to minor version `0.12.x` while pre-1.0).

Structure the Swift package into three targets from day one:

1. `FaderRelayCore`: Portable, pure-Swift library with zero Apple-framework imports. Owns MCP server wiring, tool schemas, codecs (MCU/HUI, OSC), and session state models. Built and unit-tested on both Linux and macOS CI runners.
2. `FaderRelayMac`: macOS-only adapter layer (`CoreMIDI`, `ApplicationServices`/`AXUIElement`, `CoreGraphics`/`CGEvent`, `AppKit`/`NSWorkspace`). Guarded with `#if os(macOS)` so Linux builds stay green.
3. `faderrelay`: Single native CLI executable serving MCP over `StdioTransport` by default, with optional loopback-only Streamable HTTP planned for a follow-up ADR.

Toolchain choices:
- **Swift version:** `swift-tools-version: 6.1` with Swift 6 strict concurrency checking.
- **Formatting & linting:** Built-in `swift format` / `swift format lint --strict` (ships with the Swift 6 toolchain, no third-party linter install required).
- **Testing:** Swift Testing (`import Testing`), using `InMemoryTransport` for deterministic MCP protocol tests in `FaderRelayCoreTests` and guarded integration tests in `FaderRelayMacTests`.
- **Distribution:** Signed, notarized universal binary (`arm64` + `x86_64`) via GitHub Releases and a Homebrew tap once a Developer ID signing pipeline is configured.

## Rationale

- **Native macOS surfaces first:** Every viable Logic Pro control channel is a first-class macOS C/Objective-C/Swift API (`CoreMIDI`, `AXUIElement`, `CGEvent`, `NSWorkspace`). Both widely used Logic Pro MCP prior-art implementations (`MongLong0214/logic-pro-mcp` and `koltyj/logic-pro-mcp`) use Swift 6 and `modelcontextprotocol/swift-sdk`.
- **Single binary and single toolchain:** A hybrid TypeScript + Swift split forces two toolchains, two CI pipelines, an internal IPC schema to version and synchronize, and still requires downloading and signing a native macOS binary—erasing most of `npx`'s zero-friction distribution advantage.
- **Cross-platform core CI:** `modelcontextprotocol/swift-sdk` `0.12.1` supports Linux, allowing fast, inexpensive Ubuntu CI jobs for `FaderRelayCore` unit and protocol tests alongside macOS runner jobs for native adapters.

## Alternatives Considered

- **Pure TypeScript (Node.js / Bun):** Strongest MCP SDK reference implementation and easy `npx` onboarding, but lacks viable native bindings for CoreMIDI virtual ports, `AXUIElement`, and `CGEvent`—degrading into the hybrid architecture in practice.
- **Pure Python (PyObjC):** Familiar scripting ergonomics and `uvx` distribution, but PyObjC bridges for CoreMIDI/AX/CGEvent add fragility, startup latency, and awkward macOS TCC attribution to the Python interpreter binary.
- **Hybrid (Node.js MCP frontend + Swift native helper):** Strongest runner-up. Keeps the reference TypeScript SDK at the protocol edge, at the cost of dual runtimes, IPC serialization overhead, and coordinated binary packaging.

## Dissent, Open Risks, and Triggers to Revisit

Although the council voted 3-0 for Pure Swift, two material caveats were raised and must be tracked:

1. **MCP specification revision lag (GPT 6.2 Sol):** `modelcontextprotocol/swift-sdk` `0.12.1` implements MCP through revision `2025-11-25`, whereas the TypeScript SDK tracks newer revisions (e.g., `2026-07-28`). **Trigger to revisit:** if a required desktop MCP client drops backwards compatibility with `2025-11-25` before `swift-sdk` catches up, either contribute upstream to `swift-sdk` or add a thin Node.js frontend over a versioned local transport.
2. **macOS TCC permission attribution (GLM 5.3 vs. Claude Opus 5.5):** GLM 5.3 advocated starting immediately with a persistent LaunchAgent daemon (`faderrelay serve`) plus a thin stdio proxy so TCC grants bind to one signed bundle. Claude Opus 5.5 cautioned that under stdio, macOS frequently attributes TCC permissions to the parent host app (terminal or desktop MCP client) unless the client disclaims responsibility, and ad-hoc signatures reset grants across rebuilds. **Action:** keep the bootstrap skeleton as a single direct stdio executable and run a dedicated TCC attribution spike (Claude Desktop, terminal host, LaunchAgent; ad-hoc vs. Developer ID signing) before committing to a daemon architecture in a follow-up ADR.
3. **Signing and notarization cost (Claude Opus 5.5):** Stable TCC persistence across releases likely requires an Apple Developer ID ($99/year). Local development and CI work with ad-hoc builds until release distribution is wired.

## Consequences

- `Package.swift` establishes `FaderRelayCore`, `FaderRelayMac`, and `faderrelay`.
- All control-surface choices (Mackie Control/HUI, OSC, Lua control-surface scripts, AX tree, CGEvent, Scripter) and transport/daemon topology remain decoupled from this runtime decision and will be documented in subsequent ADRs under `docs/adr/`.
