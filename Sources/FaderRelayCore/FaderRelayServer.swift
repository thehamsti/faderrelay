import Foundation
import MCP

public enum FaderRelayToolName {
  public static let ping = "faderrelay_ping"
  public static let transportPlay = "transport_play"
  public static let transportStop = "transport_stop"
  public static let transportRecord = "transport_record"
  public static let transportLocate = "transport_locate"
  public static let transportState = "transport_state"
  public static let tempoGet = "tempo_get"
  public static let tempoSet = "tempo_set"
}

public enum FaderRelayCLICommand: Sendable, Equatable {
  case runServer
  case printVersion
  case printHelp
  case invalidArgument(String)

  public static func parse(_ arguments: [String]) -> FaderRelayCLICommand {
    guard let first = arguments.first else {
      return .runServer
    }
    if arguments.count == 1 {
      switch first {
      case "--version", "-v":
        return .printVersion
      case "--help", "-h":
        return .printHelp
      default:
        return .invalidArgument(first)
      }
    }
    return .invalidArgument(arguments.joined(separator: " "))
  }
}

private struct ErrorResponsePayload: Encodable {
  let code: String
  let dispatched: Bool
  let message: String
  let surface: String?
}

public struct FaderRelayServerFactory: Sendable {
  private let transportController: TransportController?
  private let tempoService: any TempoService

  public init(
    transportController: TransportController? = nil,
    tempoService: any TempoService = UnsupportedMIDITempoService()
  ) {
    self.transportController = transportController
    self.tempoService = tempoService
  }

  public func makeServer() async -> Server {
    let server = Server(
      name: ServerMetadata.name,
      version: ServerMetadata.version,
      capabilities: .init(
        tools: .init(listChanged: false)
      )
    )

    await server.withMethodHandler(ListTools.self) { _ in
      .init(tools: Self.registeredTools)
    }

    await server.withMethodHandler(CallTool.self) { params in
      await self.handleToolCall(params)
    }

    return server
  }

  public static let registeredTools: [Tool] = [
    Tool(
      name: FaderRelayToolName.ping,
      description: "Check that the FaderRelay MCP server is reachable and report server metadata.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
          "message": .object([
            "type": .string("string"),
            "description": .string("Optional message to echo back."),
          ])
        ]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Ping Server",
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.transportPlay,
      description:
        "Start Logic Pro playback over Mackie Control Universal (MCU Note 0x5E) and report whether MCU LED feedback confirmed playback.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([:]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Transport Play",
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.transportStop,
      description:
        "Stop Logic Pro playback over MCU (Note 0x5D). Skips sending when MCU feedback already confirms stopped unless force=true.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
          "force": .object([
            "type": .string("boolean"),
            "description": .string(
              "Send Stop even if MCU feedback already reports stopped (in Logic Pro, a second Stop may jump the playhead to bar 1)."
            ),
          ])
        ]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Transport Stop",
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: false,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.transportRecord,
      description:
        "Trigger Logic Pro record over MCU (Note 0x5F). Surfaces a warning when Replace mode LED is active.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([:]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Transport Record",
        readOnlyHint: false,
        destructiveHint: true,
        idempotentHint: false,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.transportLocate,
      description:
        "Locate Logic Pro playhead to an absolute SMPTE timecode via MTC Full Frame (default) or MMC Locate over FaderRelay Sync. Bar/beat locate returns unsupported on the MIDI-only surface.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
          "smpte": .object([
            "type": .string("string"),
            "description": .string(
              "Absolute SMPTE timecode formatted as HH:MM:SS:FF or HH:MM:SS:FF.sf (semicolon allowed before frames only for 29.97df)."
            ),
          ]),
          "frame_rate": .object([
            "type": .string("string"),
            "enum": .array([.string("24"), .string("25"), .string("29.97df"), .string("30")]),
            "description": .string("Required with smpte. Project SMPTE frame rate."),
          ]),
          "protocol": .object([
            "type": .string("string"),
            "enum": .array([.string("mtc"), .string("mmc")]),
            "description": .string(
              "Optional sync wire protocol: 'mtc' (MTC Full Frame, default) or 'mmc' (MMC Locate)."
            ),
          ]),
          "bar": .object([
            "type": .string("integer"),
            "minimum": .int(1),
            "description": .string(
              "Target musical bar (unsupported over CoreMIDI/MCU; fails closed with unsupported)."
            ),
          ]),
          "beat": .object([
            "type": .string("integer"),
            "minimum": .int(1),
            "description": .string(
              "Target beat within bar (unsupported over CoreMIDI/MCU; fails closed with unsupported)."
            ),
          ]),
        ]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Transport Locate",
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.transportState,
      description:
        "Read cached MCU surface binding status, transport LEDs (off/flashing/on), 7-segment display mode/text, and feedback age.",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([:]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Transport State",
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.tempoGet,
      description:
        "Read Logic Pro project tempo in BPM. Returns structured unsupported on the CoreMIDI-only backend (Accessibility surface planned for ADR 0003).",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([:]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Get Tempo",
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
    Tool(
      name: FaderRelayToolName.tempoSet,
      description:
        "Set Logic Pro project tempo in BPM (5.0 to 999.0). Returns structured unsupported on the CoreMIDI-only backend (Accessibility surface planned for ADR 0003).",
      inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
          "bpm": .object([
            "type": .string("number"),
            "minimum": .double(5.0),
            "maximum": .double(999.0),
            "description": .string("Target tempo in beats per minute (5.0 to 999.0)."),
          ])
        ]),
        "required": .array([.string("bpm")]),
        "additionalProperties": .bool(false),
      ]),
      annotations: .init(
        title: "Set Tempo",
        readOnlyHint: false,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
      )
    ),
  ]

  public func handleToolCall(_ params: CallTool.Parameters) async -> CallTool.Result {
    switch params.name {
    case FaderRelayToolName.ping:
      if let rejection = Self.rejectUnknownKeys(
        params.arguments,
        allowed: ["message"],
        surface: nil
      ) {
        return rejection
      }
      return Self.handlePing(params.arguments)

    case FaderRelayToolName.transportPlay:
      if let rejection = Self.rejectUnknownKeys(params.arguments, allowed: [], surface: "mcu") {
        return rejection
      }
      return await withController { controller in
        let outcome = try await controller.play()
        return Self.encodeResult(outcome, isError: false)
      }

    case FaderRelayToolName.transportStop:
      if let rejection = Self.rejectUnknownKeys(
        params.arguments,
        allowed: ["force"],
        surface: "mcu"
      ) {
        return rejection
      }
      let force: Bool
      if let rawForce = params.arguments?["force"] {
        guard let parsed = rawForce.boolValue else {
          return Self.errorResult(
            code: "invalid_argument",
            message: "Argument 'force' must be a boolean.",
            surface: "mcu"
          )
        }
        force = parsed
      } else {
        force = false
      }
      return await withController { controller in
        let outcome = try await controller.stop(force: force)
        return Self.encodeResult(outcome, isError: false)
      }

    case FaderRelayToolName.transportRecord:
      if let rejection = Self.rejectUnknownKeys(params.arguments, allowed: [], surface: "mcu") {
        return rejection
      }
      return await withController { controller in
        let outcome = try await controller.record()
        return Self.encodeResult(outcome, isError: false)
      }

    case FaderRelayToolName.transportLocate:
      if let rejection = Self.rejectUnknownKeys(
        params.arguments,
        allowed: ["smpte", "frame_rate", "protocol", "bar", "beat"],
        surface: "midi"
      ) {
        return rejection
      }
      return await handleLocate(params.arguments)

    case FaderRelayToolName.transportState:
      if let rejection = Self.rejectUnknownKeys(params.arguments, allowed: [], surface: "mcu") {
        return rejection
      }
      return await withController { controller in
        let snapshot = await controller.stateSnapshot()
        return Self.encodeResult(snapshot, isError: false)
      }

    case FaderRelayToolName.tempoGet:
      if let rejection = Self.rejectUnknownKeys(params.arguments, allowed: [], surface: "midi") {
        return rejection
      }
      let result = await tempoService.getTempo()
      return Self.encodeResult(result, isError: result.isError)

    case FaderRelayToolName.tempoSet:
      if let rejection = Self.rejectUnknownKeys(
        params.arguments,
        allowed: ["bpm"],
        surface: "midi"
      ) {
        return rejection
      }
      guard let rawBPM = params.arguments?["bpm"], let bpm = Self.numericValue(rawBPM) else {
        return Self.errorResult(
          code: "invalid_argument",
          message: "Missing or non-numeric required argument 'bpm'.",
          surface: "midi"
        )
      }
      let result = await tempoService.setTempo(bpm: bpm)
      return Self.encodeResult(result, isError: result.isError)

    default:
      return Self.errorResult(
        code: "unknown_tool",
        message: "Unknown tool: \(params.name)",
        surface: nil
      )
    }
  }

  private func handleLocate(_ arguments: [String: Value]?) async -> CallTool.Result {
    let rawSMPTE = arguments?["smpte"]
    let rawBar = arguments?["bar"]
    let rawBeat = arguments?["beat"]
    let hasSMPTE = rawSMPTE != nil
    let hasBarOrBeat = rawBar != nil || rawBeat != nil

    if hasSMPTE && hasBarOrBeat {
      return Self.errorResult(
        code: "invalid_argument",
        message: "Specify either 'smpte' or 'bar'/'beat', not both.",
        surface: "midi"
      )
    }

    if hasBarOrBeat {
      if arguments?["frame_rate"] != nil || arguments?["protocol"] != nil {
        return Self.errorResult(
          code: "invalid_argument",
          message: "Arguments 'frame_rate' and 'protocol' apply only to 'smpte' targets.",
          surface: "midi"
        )
      }
      if let rawBar {
        guard let bar = rawBar.intValue, bar >= 1 else {
          return Self.errorResult(
            code: "invalid_argument",
            message: "Argument 'bar' must be an integer >= 1.",
            surface: "midi"
          )
        }
      } else {
        return Self.errorResult(
          code: "invalid_argument",
          message: "Argument 'beat' requires 'bar'.",
          surface: "midi"
        )
      }
      if let rawBeat {
        guard let beat = rawBeat.intValue, beat >= 1 else {
          return Self.errorResult(
            code: "invalid_argument",
            message: "Argument 'beat' must be an integer >= 1.",
            surface: "midi"
          )
        }
      }
      return Self.errorResult(
        code: "unsupported",
        message:
          "Absolute bar/beat locate is unsupported over CoreMIDI/MCU/MMC because musical-to-SMPTE conversion is invalid across tempo changes. Planned for ADR 0003 (Accessibility).",
        surface: "midi"
      )
    }

    guard let rawSMPTE else {
      return Self.errorResult(
        code: "invalid_argument",
        message: "Missing target: provide 'smpte' with 'frame_rate' (24, 25, 29.97df, or 30).",
        surface: "midi"
      )
    }
    guard let smpteText = rawSMPTE.stringValue else {
      return Self.errorResult(
        code: "invalid_argument",
        message: "Argument 'smpte' must be a string formatted as HH:MM:SS:FF.",
        surface: "midi"
      )
    }

    guard let rateRaw = arguments?["frame_rate"]?.stringValue,
      let frameRate = SMPTEFrameRate(rawValue: rateRaw)
    else {
      return Self.errorResult(
        code: "invalid_argument",
        message: "Missing or invalid 'frame_rate'; expected one of: 24, 25, 29.97df, 30.",
        surface: "midi"
      )
    }

    let locateProtocol: LocateProtocol
    if let rawProtocol = arguments?["protocol"] {
      guard let protoString = rawProtocol.stringValue,
        let parsed = LocateProtocol(rawValue: protoString)
      else {
        return Self.errorResult(
          code: "invalid_argument",
          message: "Invalid 'protocol'; expected 'mtc' or 'mmc'.",
          surface: "midi"
        )
      }
      locateProtocol = parsed
    } else {
      locateProtocol = .mtc
    }

    let position: SMPTEPosition
    do {
      position = try SMPTEPosition.parse(smpteText, frameRate: frameRate)
    } catch {
      return Self.errorResult(
        code: "invalid_argument",
        message: "Invalid SMPTE timecode '\(smpteText)' for \(frameRate.rawValue) fps: \(error)",
        surface: locateProtocol == .mtc ? "mtc_full_frame" : "mmc_locate"
      )
    }

    return await withController { controller in
      let outcome = try await controller.locate(smpte: position, protocol: locateProtocol)
      return Self.encodeResult(outcome, isError: false)
    }
  }

  private func withController(
    _ body: (TransportController) async throws -> CallTool.Result
  ) async -> CallTool.Result {
    guard let transportController else {
      return Self.errorResult(
        code: "transport_unavailable",
        message:
          "CoreMIDI transport port is unavailable in this environment (requires macOS with CoreMIDI).",
        surface: "midi"
      )
    }
    do {
      return try await body(transportController)
    } catch is CancellationError {
      return Self.errorResult(
        code: "cancelled",
        message: "Transport request was cancelled before MIDI dispatch.",
        surface: "midi"
      )
    } catch {
      return Self.errorResult(
        code: "send_failed",
        message: "Failed to dispatch MIDI transport command: \(error)",
        surface: "midi"
      )
    }
  }

  private static func rejectUnknownKeys(
    _ arguments: [String: Value]?,
    allowed: Set<String>,
    surface: String?
  ) -> CallTool.Result? {
    guard let arguments else { return nil }
    let unknown = arguments.keys.filter { !allowed.contains($0) }.sorted()
    guard !unknown.isEmpty else { return nil }
    return errorResult(
      code: "invalid_argument",
      message: "Unknown argument(s): \(unknown.joined(separator: ", ")).",
      surface: surface
    )
  }

  private static func handlePing(_ arguments: [String: Value]?) -> CallTool.Result {
    if let rawMessage = arguments?["message"], rawMessage.stringValue == nil {
      return errorResult(
        code: "invalid_argument",
        message: "Argument 'message' must be a string.",
        surface: nil
      )
    }
    let message = arguments?["message"]?.stringValue
    var payload: [String: String] = [
      "status": "ok",
      "server": ServerMetadata.name,
      "version": ServerMetadata.version,
    ]
    if let message, !message.isEmpty {
      payload["echo"] = message
    }
    return encodeResult(payload, isError: false)
  }

  private static func numericValue(_ value: Value) -> Double? {
    if let doubleValue = value.doubleValue {
      return doubleValue
    }
    if let intValue = value.intValue {
      return Double(intValue)
    }
    return nil
  }

  private static func errorResult(
    code: String,
    message: String,
    surface: String?
  ) -> CallTool.Result {
    encodeResult(
      ErrorResponsePayload(
        code: code,
        dispatched: false,
        message: message,
        surface: surface
      ),
      isError: true
    )
  }

  private static func encodeResult<T: Encodable>(_ value: T, isError: Bool) -> CallTool.Result {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(value)
      let json = String(decoding: data, as: UTF8.self)
      return .init(
        content: [.text(text: json, annotations: nil, _meta: nil)],
        isError: isError
      )
    } catch {
      return .init(
        content: [
          .text(text: "Failed to encode response: \(error)", annotations: nil, _meta: nil)
        ],
        isError: true
      )
    }
  }
}
