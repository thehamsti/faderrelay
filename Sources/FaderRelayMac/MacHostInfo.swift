import Foundation

#if os(macOS)
  import AppKit
#endif

public struct MacHostInfo: Sendable, Equatable {
  public static let logicBundleIdentifier = "com.apple.logic10"

  public let isMacOS: Bool
  public let isLogicProRunning: Bool

  public init(isMacOS: Bool, isLogicProRunning: Bool) {
    self.isMacOS = isMacOS
    self.isLogicProRunning = isLogicProRunning
  }
}

public enum MacHostProbe {
  public static func inspect() -> MacHostInfo {
    #if os(macOS)
      let running = NSRunningApplication.runningApplications(
        withBundleIdentifier: MacHostInfo.logicBundleIdentifier
      )
      return MacHostInfo(isMacOS: true, isLogicProRunning: !running.isEmpty)
    #else
      return MacHostInfo(isMacOS: false, isLogicProRunning: false)
    #endif
  }
}
