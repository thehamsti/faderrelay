// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "FaderRelay",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .library(
      name: "FaderRelayCore",
      targets: ["FaderRelayCore"]
    ),
    .library(
      name: "FaderRelayMac",
      targets: ["FaderRelayMac"]
    ),
    .executable(
      name: "faderrelay",
      targets: ["faderrelay"]
    ),
  ],
  dependencies: [
    .package(
      url: "https://github.com/modelcontextprotocol/swift-sdk.git",
      "0.12.1"..<"0.13.0"
    )
  ],
  targets: [
    .target(
      name: "FaderRelayCore",
      dependencies: [
        .product(name: "MCP", package: "swift-sdk")
      ]
    ),
    .target(
      name: "FaderRelayMac",
      dependencies: [
        "FaderRelayCore"
      ]
    ),
    .executableTarget(
      name: "faderrelay",
      dependencies: [
        "FaderRelayCore",
        "FaderRelayMac",
        .product(name: "MCP", package: "swift-sdk"),
      ]
    ),
    .testTarget(
      name: "FaderRelayCoreTests",
      dependencies: [
        "FaderRelayCore",
        .product(name: "MCP", package: "swift-sdk"),
      ]
    ),
    .testTarget(
      name: "FaderRelayMacTests",
      dependencies: [
        "FaderRelayCore",
        "FaderRelayMac",
      ]
    ),
  ]
)
