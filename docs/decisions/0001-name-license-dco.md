# Decision 0001: Project Name, License, and Contribution Governance

- **Status:** Accepted
- **Date:** 2026-11-30
- **Council Panel:** Claude Opus 5.5 (`claudeAgent_claude_proxy`), GPT 6.2 Sol (`codex_codex_proxy`), GLM 5.3 (`opencode`)

## Context

We are bootstrapping an open-source local Model Context Protocol (MCP) server for macOS that enables AI agents to inspect, edit, play, and drive Logic Pro. Before creating the public repository under `thehamsti`, we ran a three-provider council to independently evaluate four foundational decisions with high change cost:

1. Trademark-safe project and repository name
2. Open-source license
3. Contribution governance (DCO vs. CLA)
4. Implementation language and runtime (recorded in [ADR 0001](../adr/0001-swift-runtime.md))

## Vote Summary

| Decision | Claude Opus 5.5 | GPT 6.2 Sol | GLM 5.3 | Outcome |
| --- | --- | --- | --- | --- |
| Project name | `faderpilot` | `faderrelay` | `syllog` | **`faderrelay`** |
| License | MIT | MIT | MIT | **MIT** (3-0) |
| Governance | DCO | DCO | DCO | **DCO** (3-0) |
| Runtime | Pure Swift | Pure Swift | Pure Swift | **Pure Swift** (3-0) |

## 1. Project Name: `faderrelay` (FaderRelay)

### Decision

Adopt **FaderRelay** as the project name, `thehamsti/faderrelay` as the GitHub repository, and `faderrelay` as the CLI binary and future package identifier. Use "Logic Pro" only descriptively in nominative fair use, accompanied by an explicit non-affiliation disclaimer:

> Not affiliated with or endorsed by Apple Inc. Logic Pro is a trademark of Apple Inc.

### Availability Verification (2026-11-30)

All top council candidates were checked against GitHub repository search, `thehamsti/*`, npm, PyPI, and Homebrew formulae/casks:

| Candidate | GitHub Matches | `thehamsti/*` | npm | PyPI | Homebrew Formula | Homebrew Cask |
| --- | --- | --- | --- | --- | --- | --- |
| `faderrelay` | 0 | Free | Free (404) | Free (404) | Free (404) | Free (404) |
| `faderpilot` | 0 | Free | Free (404) | Free (404) | Free (404) | Free (404) |
| `syllog` | 339 | Free | Free (404) | Free (404) | Free (404) | Free (404) |
| `fadercue` | 0 | Free | Free (404) | Free (404) | Free (404) | Free (404) |
| `faderwright` | 0 | Free | Free (404) | Free (404) | Free (404) | Free (404) |
| `tracklatch` | 0 | Free | Free (404) | Free (404) | Free (404) | Free (404) |

### Rationale and Dissent

- **Why `faderrelay`:** Two of three council delegates independently converged on the `fader*` audio-control metaphor (`faderrelay` and `faderpilot`). "Fader" immediately places the tool in DAW control; "relay" accurately describes an MCP bridge between agents and a local DAW without restricting future expansion beyond mixing. It uses generic audio and systems vocabulary independent of Apple marks, has zero registry collisions, and has no competing audio software product under that name.
- **Dissent — `faderpilot` (Claude Opus 5.5):** Clear across registries and evocative of agent-steered faders, but Claude Opus 5.5 explicitly noted phonetic and visual proximity to PreSonus **FaderPort**, an established hardware DAW control surface in the same domain. `faderrelay` avoids that confusion risk while preserving the same audio-control clarity.
- **Dissent — `syllog` (GLM 5.3):** Clever pun on "syllogism" / "Logic", short to type, and trademark-safe from Apple. However, verification found 339 existing GitHub repositories matching `syllog`, and the name does not communicate audio or DAW control to users browsing MCP tools.
- **Caveat:** Registry availability is not formal trademark clearance. A USPTO/EUIPO search in software and audio classes should be run before any commercial branding or paid promotion.

## 2. License: MIT

### Decision

License the repository under the **MIT License**.

### Rationale and Dissent

- **Unanimous (3-0):** All four studied prior-art projects (`MongLong0214/logic-pro-mcp`, `koltyj/logic-pro-mcp`, `rosasynthesiz/logic-pro-mcp`, `ahujasid/ableton-mcp`) use MIT. Aligning on MIT simplifies code reuse (preserving upstream notices) and matches MCP ecosystem expectations.
- **Strongest counterargument (Apache-2.0):** All three delegates noted Apache-2.0's explicit patent grant and patent-retaliation clause, plus clearer corporate legal review. Because this is an individual-maintained MIDI/UI automation bridge with no patent portfolio or dual-licensing plan, Apache-2.0's NOTICE ceremony is unnecessary overhead.

## 3. Contribution Governance: DCO

### Decision

Adopt the **Developer Certificate of Origin (DCO 1.1)** via `Signed-off-by` commit trailers (`git commit -s`), enforced automatically in GitHub Actions CI.

### Rationale and Dissent

- **Unanimous (3-0):** DCO records contributor provenance ("I wrote this or have the right to submit it under the project license") without requiring a legal entity, signing portal, or contributor assignment agreement. Provenance is valuable when contributions may involve control-surface mappings or reverse-engineered protocol layouts.
- **Why not a CLA:** A CLA is only justified when the maintainer needs rights beyond the inbound license (such as proprietary relicensing or foundation transfer). None apply here.
- **Strongest counterargument (no gate / inbound=outbound):** DCO adds minor friction for first-time or GitHub web-editor contributors. Clear `git rebase --signoff` instructions in `CONTRIBUTING.md`, a PR template reminder, and explicit CI failure messages mitigate this cost.
