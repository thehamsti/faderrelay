import Foundation
import MCP

public enum FaderRelayToolName {
  public static let ping = "faderrelay_ping"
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

public struct FaderRelayServerFactory: Sendable {
  public init() {}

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
      Self.handleToolCall(params)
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
      ])
    )
  ]

  public static func handleToolCall(_ params: CallTool.Parameters) -> CallTool.Result {
    switch params.name {
    case FaderRelayToolName.ping:
      let message = params.arguments?["message"]?.stringValue
      var payload: [String: String] = [
        "status": "ok",
        "server": ServerMetadata.name,
        "version": ServerMetadata.version,
      ]
      if let message, !message.isEmpty {
        payload["echo"] = message
      }
      do {
        let encoded = try encodeSortedJSON(payload)
        return .init(
          content: [.text(text: encoded, annotations: nil, _meta: nil)],
          isError: false
        )
      } catch {
        return .init(
          content: [
            .text(text: "Failed to encode response: \(error)", annotations: nil, _meta: nil)
          ],
          isError: true
        )
      }
    default:
      return .init(
        content: [.text(text: "Unknown tool: \(params.name)", annotations: nil, _meta: nil)],
        isError: true
      )
    }
  }

  private static func encodeSortedJSON(_ dictionary: [String: String]) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(dictionary)
    return String(decoding: data, as: UTF8.self)
  }
}
