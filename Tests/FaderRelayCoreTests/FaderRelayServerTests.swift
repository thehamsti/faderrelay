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
      FaderRelayCLICommand.parse(["--version", "--help"]) == .invalidArgument("--version --help"))
  }

  @Test("lists and executes faderrelay_ping over MCP")
  func listAndCallPingTool() async throws {
    let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
    let server = await FaderRelayServerFactory().makeServer()
    let client = Client(name: "faderrelay-test-client", version: "0.0.1")

    try await server.start(transport: serverTransport)
    _ = try await client.connect(transport: clientTransport)

    let (tools, _) = try await client.listTools()
    #expect(tools.map(\.name) == [FaderRelayToolName.ping])

    let (content, isError) = try await client.callTool(
      name: FaderRelayToolName.ping,
      arguments: ["message": .string("hello")]
    )
    #expect(isError != true)
    guard case .text(let body, _, _) = content.first else {
      Issue.record("Expected text response from faderrelay_ping")
      return
    }
    let decoded = try JSONDecoder().decode([String: String].self, from: Data(body.utf8))
    #expect(decoded["status"] == "ok")
    #expect(decoded["server"] == ServerMetadata.name)
    #expect(decoded["version"] == ServerMetadata.version)
    #expect(decoded["echo"] == "hello")

    let (_, unknownIsError) = try await client.callTool(name: "nonexistent_tool")
    #expect(unknownIsError == true)

    await client.disconnect()
    await server.stop()
  }
}
