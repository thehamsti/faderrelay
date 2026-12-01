import FaderRelayCore
import FaderRelayMac
import Foundation
import MCP

@main
struct FaderRelayCLI {
  private static let usageText = """
    \(ServerMetadata.name) \(ServerMetadata.version)
    \(ServerMetadata.summary)

    Usage:
      faderrelay            Start the MCP server over stdio
      faderrelay --version  Print version information
      faderrelay --help     Show this help message
    """

  static func main() async throws {
    let command = FaderRelayCLICommand.parse(Array(CommandLine.arguments.dropFirst()))

    switch command {
    case .printVersion:
      print("\(ServerMetadata.name) \(ServerMetadata.version)")
    case .printHelp:
      print(usageText)
    case .invalidArgument(let argument):
      let message = "Error: unknown argument '\(argument)'\n\n\(usageText)\n"
      FileHandle.standardError.write(Data(message.utf8))
      exit(2)
    case .runServer:
      let controller = makeTransportController()
      if let controller {
        await controller.start()
      }
      let factory = FaderRelayServerFactory(transportController: controller)
      let server = await factory.makeServer()
      let transport = StdioTransport()
      do {
        try await server.start(transport: transport)
        await server.waitUntilCompleted()
      } catch {
        if let controller {
          await controller.shutdown()
        }
        throw error
      }
      if let controller {
        await controller.shutdown()
      }
    }
  }

  private static func makeTransportController() -> TransportController? {
    #if os(macOS)
      do {
        let port = try CoreMIDITransportPort()
        return TransportController(port: port, announceOnStart: true)
      } catch {
        let message = "Warning: CoreMIDI virtual transport unavailable: \(error)\n"
        FileHandle.standardError.write(Data(message.utf8))
        return nil
      }
    #else
      return nil
    #endif
  }
}
