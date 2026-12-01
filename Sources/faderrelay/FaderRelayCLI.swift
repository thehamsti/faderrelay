import FaderRelayCore
import Foundation
import MCP

@main
struct FaderRelayCLI {
  static func main() async throws {
    let arguments = Array(CommandLine.arguments.dropFirst())

    if arguments.contains("--version") || arguments.contains("-v") {
      print("\(ServerMetadata.name) \(ServerMetadata.version)")
      return
    }

    if arguments.contains("--help") || arguments.contains("-h") {
      print(
        """
        \(ServerMetadata.name) \(ServerMetadata.version)
        \(ServerMetadata.summary)

        Usage:
          faderrelay            Start the MCP server over stdio
          faderrelay --version  Print version information
          faderrelay --help     Show this help message
        """
      )
      return
    }

    let factory = FaderRelayServerFactory()
    let server = await factory.makeServer()
    let transport = StdioTransport()
    try await server.start(transport: transport)
    await server.waitUntilCompleted()
  }
}
