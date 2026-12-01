import FaderRelayMac
import Foundation
import Testing

@Suite("FaderRelayMac Host Probe")
struct LogicIntegrationTests {
  @Test("reports platform accurately without launching Logic Pro")
  func inspectHost() {
    let info = MacHostProbe.inspect()
    #if os(macOS)
      #expect(info.isMacOS == true)
    #else
      #expect(info.isMacOS == false)
      #expect(info.isLogicProRunning == false)
    #endif
  }

  @Test(
    "verifies live Logic Pro session when explicitly opted in",
    .enabled(if: ProcessInfo.processInfo.environment["FADERRELAY_LIVE_LOGIC_TESTS"] == "1")
  )
  func liveLogicProIntegrationPlaceholder() {
    let info = MacHostProbe.inspect()
    #expect(info.isMacOS == true)
    #expect(info.isLogicProRunning == true)
  }
}
