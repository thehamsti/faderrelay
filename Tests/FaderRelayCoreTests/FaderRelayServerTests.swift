import FaderRelayCore
import Foundation
import MCP
import Testing

@Suite("FaderRelayCore MCP Server")
struct FaderRelayServerTests {
  @Test("exposes server metadata")
  func serverMetadata() {
    #expect(ServerMetadata.name == "faderrelay")
    #expect(!ServerMetadata.version.isEmpty)
  }

  @Test("parses CLI arguments and rejects unknown flags")
  func cliArgumentParsing() {
    #expect(FaderRelayCLICommand.parse([]) == .runServer)
    #expect(FaderRelayCLICommand.parse(["--version"]) == .printVersion)
    #expect(FaderRelayCLICommand.parse(["-v"]) == .printVersion)
    #expect(FaderRelayCLICommand.parse(["--help"]) == .printHelp)
    #expect(FaderRelayCLICommand.parse(["-h"]) == .printHelp)
    #expect(FaderRelayCLICommand.parse(["--bogus"]) == .invalidArgument("--bogus"))
    #expect(
      FaderRelayCLICommand.parse(["--version", "--help"]) == .invalidArgument("--version --help")
    )
  }

  @Test("registers all transport and tempo MCP tools with expected annotations")
  func listsToolsAndAnnotations() async throws {
    let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
    let server = await FaderRelayServerFactory().makeServer()
    let client = Client(name: "faderrelay-test-client", version: "0.0.1")

    try await server.start(transport: serverTransport)
    _ = try await client.connect(transport: clientTransport)

    let (tools, _) = try await client.listTools()
    #expect(
      tools.map(\.name) == [
        FaderRelayToolName.ping,
        FaderRelayToolName.transportPlay,
        FaderRelayToolName.transportStop,
        FaderRelayToolName.transportRecord,
        FaderRelayToolName.transportLocate,
        FaderRelayToolName.transportState,
        FaderRelayToolName.tempoGet,
        FaderRelayToolName.tempoSet,
      ]
    )

    let stopTool = tools.first(where: { $0.name == FaderRelayToolName.transportStop })
    #expect(stopTool?.annotations.idempotentHint == false)

    let recordTool = tools.first(where: { $0.name == FaderRelayToolName.transportRecord })
    #expect(recordTool?.annotations.destructiveHint == true)
    #expect(recordTool?.annotations.idempotentHint == false)

    let stateTool = tools.first(where: { $0.name == FaderRelayToolName.transportState })
    #expect(stateTool?.annotations.readOnlyHint == true)

    await client.disconnect()
    await server.stop()
  }

  @Test("executes ping, transport tools, locate validation, and fail-closed tempo tools over MCP")
  func callsTransportAndTempoToolsOverMCP() async throws {
    let port = MockMIDITransportPort()
    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F)
      ) {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F),
          .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x00),
        ])
      } else if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F)
      ) {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x00),
          .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x00),
          .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F),
        ])
      } else if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x7F)
      ) {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x7F)
        ])
      }
    }

    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(200))
    await controller.start()

    let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
    let server = await FaderRelayServerFactory(transportController: controller).makeServer()
    let client = Client(name: "faderrelay-test-client", version: "0.0.1")

    try await server.start(transport: serverTransport)
    _ = try await client.connect(transport: clientTransport)

    let (pingContent, pingError) = try await client.callTool(
      name: FaderRelayToolName.ping,
      arguments: ["message": .string("hello")]
    )
    #expect(pingError != true)
    let pingJSON = try decodeTextJSON([String: String].self, from: pingContent)
    #expect(pingJSON["status"] == "ok")
    #expect(pingJSON["echo"] == "hello")

    let (playContent, playError) = try await client.callTool(name: FaderRelayToolName.transportPlay)
    #expect(playError != true)
    let playOutcome = try decodeTextJSON(TransportActionOutcome.self, from: playContent)
    #expect(playOutcome.status == .confirmed)
    #expect(playOutcome.observed.playLED == .on)

    let (stopContent, stopError) = try await client.callTool(name: FaderRelayToolName.transportStop)
    #expect(stopError != true)
    let stopOutcome = try decodeTextJSON(TransportActionOutcome.self, from: stopContent)
    #expect(stopOutcome.status == .confirmed)
    #expect(stopOutcome.observed.stopLED == .on)

    let (recordContent, recordError) = try await client.callTool(
      name: FaderRelayToolName.transportRecord
    )
    #expect(recordError != true)
    let recordOutcome = try decodeTextJSON(TransportActionOutcome.self, from: recordContent)
    #expect(recordOutcome.status == .confirmed)
    #expect(recordOutcome.observed.recordLED == .on)

    let (locateContent, locateError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: [
        "smpte": .string("01:02:03:04"),
        "frame_rate": .string("25"),
        "protocol": .string("mmc"),
      ]
    )
    #expect(locateError != true)
    let locateOutcome = try decodeTextJSON(TransportActionOutcome.self, from: locateContent)
    #expect(locateOutcome.surface == "mmc_locate")
    #expect(locateOutcome.target == "01:02:03:04")
    #expect(locateOutcome.dispatched == true)

    let (barLocateContent, barLocateError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: ["bar": .int(5), "beat": .int(1)]
    )
    #expect(barLocateError == true)
    let barErrorPayload = try decodeTextJSON([String: Value].self, from: barLocateContent)
    #expect(barErrorPayload["code"]?.stringValue == "unsupported")
    #expect(barErrorPayload["dispatched"]?.boolValue == false)

    let (stateContent, stateError) = try await client.callTool(
      name: FaderRelayToolName.transportState
    )
    #expect(stateError != true)
    let stateSnapshot = try decodeTextJSON(TransportStateSnapshot.self, from: stateContent)
    #expect(stateSnapshot.surfaceBound == true)

    let (tempoGetContent, tempoGetError) = try await client.callTool(
      name: FaderRelayToolName.tempoGet
    )
    #expect(tempoGetError == true)
    let tempoGetResult = try decodeTextJSON(TempoResult.self, from: tempoGetContent)
    #expect(tempoGetResult.status == .unsupported)
    #expect(tempoGetResult.dispatched == false)

    let (tempoBadContent, tempoBadError) = try await client.callTool(
      name: FaderRelayToolName.tempoSet,
      arguments: ["bpm": .double(2000.0)]
    )
    #expect(tempoBadError == true)
    let tempoBadResult = try decodeTextJSON(TempoResult.self, from: tempoBadContent)
    #expect(tempoBadResult.status == .invalidArgument)
    #expect(tempoBadResult.dispatched == false)

    let (tempoSetContent, tempoSetError) = try await client.callTool(
      name: FaderRelayToolName.tempoSet,
      arguments: ["bpm": .double(120.0)]
    )
    #expect(tempoSetError == true)
    let tempoSetResult = try decodeTextJSON(TempoResult.self, from: tempoSetContent)
    #expect(tempoSetResult.status == .unsupported)
    #expect(tempoSetResult.dispatched == false)

    let (_, unknownIsError) = try await client.callTool(name: "nonexistent_tool")
    #expect(unknownIsError == true)

    await client.disconnect()
    await server.stop()
    await controller.shutdown()
  }

  @Test("rejects unknown arguments and malformed locate inputs before dispatching MIDI")
  func rejectsMalformedMCPRequests() async throws {
    let port = MockMIDITransportPort()
    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(50))
    await controller.start()

    let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
    let server = await FaderRelayServerFactory(transportController: controller).makeServer()
    let client = Client(name: "faderrelay-test-client", version: "0.0.1")

    try await server.start(transport: serverTransport)
    _ = try await client.connect(transport: clientTransport)

    let (extraKeyContent, extraKeyError) = try await client.callTool(
      name: FaderRelayToolName.transportRecord,
      arguments: ["unexpected": .bool(true)]
    )
    #expect(extraKeyError == true)
    let extraKeyPayload = try decodeTextJSON([String: Value].self, from: extraKeyContent)
    #expect(extraKeyPayload["code"]?.stringValue == "invalid_argument")
    #expect(extraKeyPayload["dispatched"]?.boolValue == false)
    #expect(port.sentMCUFrames.isEmpty)

    let (badSMPTEContent, badSMPTEError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: ["smpte": .int(123), "frame_rate": .string("25")]
    )
    #expect(badSMPTEError == true)
    let badSMPTEPayload = try decodeTextJSON([String: Value].self, from: badSMPTEContent)
    #expect(badSMPTEPayload["code"]?.stringValue == "invalid_argument")
    #expect(badSMPTEPayload["message"]?.stringValue?.contains("must be a string") == true)

    let (nullBarContent, nullBarError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: ["bar": .null]
    )
    #expect(nullBarError == true)
    let nullBarPayload = try decodeTextJSON([String: Value].self, from: nullBarContent)
    #expect(nullBarPayload["code"]?.stringValue == "invalid_argument")

    let (zeroBarContent, zeroBarError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: ["bar": .int(0)]
    )
    #expect(zeroBarError == true)
    let zeroBarPayload = try decodeTextJSON([String: Value].self, from: zeroBarContent)
    #expect(zeroBarPayload["code"]?.stringValue == "invalid_argument")

    let (barWithProtoContent, barWithProtoError) = try await client.callTool(
      name: FaderRelayToolName.transportLocate,
      arguments: ["bar": .int(1), "protocol": .bool(false)]
    )
    #expect(barWithProtoError == true)
    let barWithProtoPayload = try decodeTextJSON([String: Value].self, from: barWithProtoContent)
    #expect(barWithProtoPayload["code"]?.stringValue == "invalid_argument")

    #expect(port.sentSyncFrames.isEmpty)

    await client.disconnect()
    await server.stop()
    await controller.shutdown()
  }

  @Test("fails closed with transport_unavailable when no CoreMIDI port is attached")
  func failsClosedWithoutTransport() async throws {
    let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
    let server = await FaderRelayServerFactory(transportController: nil).makeServer()
    let client = Client(name: "faderrelay-test-client", version: "0.0.1")

    try await server.start(transport: serverTransport)
    _ = try await client.connect(transport: clientTransport)

    let (content, isError) = try await client.callTool(name: FaderRelayToolName.transportPlay)
    #expect(isError == true)
    let payload = try decodeTextJSON([String: Value].self, from: content)
    #expect(payload["code"]?.stringValue == "transport_unavailable")
    #expect(payload["dispatched"]?.boolValue == false)

    await client.disconnect()
    await server.stop()
  }

  private func decodeTextJSON<T: Decodable>(_ type: T.Type, from content: [Tool.Content]) throws
    -> T
  {
    guard case .text(let body, _, _) = content.first else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: [], debugDescription: "Expected text tool content")
      )
    }
    return try JSONDecoder().decode(T.self, from: Data(body.utf8))
  }
}
