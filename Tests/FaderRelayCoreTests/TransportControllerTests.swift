import FaderRelayCore
import Foundation
import Testing

struct MockSendError: Error, Equatable {}

final class MockMIDITransportPort: MIDITransportPort, @unchecked Sendable {
  let endpointNames: TransportEndpointNames
  let inboundMCUFrames: AsyncStream<MIDIFrame>

  private let lock = NSLock()
  private let continuation: AsyncStream<MIDIFrame>.Continuation
  private var sentMCUFramesStorage: [MIDIFrame] = []
  private var sentSyncFramesStorage: [MIDIFrame] = []
  private var onSendMCUHandler: (@Sendable ([MIDIFrame]) throws -> Void)?
  private var onSendSyncHandler: (@Sendable ([MIDIFrame]) throws -> Void)?

  init(endpointNames: TransportEndpointNames = TransportEndpointNames()) {
    self.endpointNames = endpointNames
    var captured: AsyncStream<MIDIFrame>.Continuation?
    self.inboundMCUFrames = AsyncStream<MIDIFrame> { continuation in
      captured = continuation
    }
    self.continuation = captured!
  }

  func setOnSendMCU(_ handler: (@Sendable ([MIDIFrame]) throws -> Void)?) {
    lock.withLock { onSendMCUHandler = handler }
  }

  func setOnSendSync(_ handler: (@Sendable ([MIDIFrame]) throws -> Void)?) {
    lock.withLock { onSendSyncHandler = handler }
  }

  var sentMCUFrames: [MIDIFrame] {
    lock.withLock { sentMCUFramesStorage }
  }

  var sentSyncFrames: [MIDIFrame] {
    lock.withLock { sentSyncFramesStorage }
  }

  func yieldInbound(_ frames: [MIDIFrame]) {
    for frame in frames {
      continuation.yield(frame)
    }
  }

  func sendMCU(_ frames: [MIDIFrame]) async throws {
    let handler = lock.withLock { () -> (@Sendable ([MIDIFrame]) throws -> Void)? in
      sentMCUFramesStorage.append(contentsOf: frames)
      return onSendMCUHandler
    }
    try handler?(frames)
  }

  func sendSync(_ frames: [MIDIFrame]) async throws {
    let handler = lock.withLock { () -> (@Sendable ([MIDIFrame]) throws -> Void)? in
      sentSyncFramesStorage.append(contentsOf: frames)
      return onSendSyncHandler
    }
    try handler?(frames)
  }

  func close() async {
    continuation.finish()
  }
}

private func waitUntil(
  timeout: Duration = .seconds(1),
  condition: @Sendable () async -> Bool
) async -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now.advanced(by: timeout)
  while clock.now < deadline {
    if await condition() {
      return true
    }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}

private func smpteDisplayFrames(_ tenChars: String) throws -> [MIDIFrame] {
  let characters = Array(tenChars)
  precondition(characters.count == 10)
  var frames: [MIDIFrame] = [
    .noteOn(channel: 0, note: MCUModeLED.smpte.rawValue, velocity: 0x7F)
  ]
  for leftIndex in 0..<10 {
    let indexFromRight = 9 - leftIndex
    let cell = MCUSevenSegmentCell(character: characters[leftIndex], hasDot: false)
    frames.append(
      try MCUCodec.encode(.timecodeDigit(indexFromRight: indexFromRight, cell: cell))
    )
  }
  return frames
}

@Suite("TransportController State Machine")
struct TransportControllerTests {
  @Test("validates MCU handshake challenge response and handles firmware requests")
  func validHandshakeAndVersionReply() async throws {
    let port = MockMIDITransportPort()
    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(100))
    await controller.start()

    let query = try MCUCodec.encode(.deviceQuery(model: .mackieControl))
    port.yieldInbound([query])

    let expectedConnectionQuery = try MCUCodec.encode(
      .hostConnectionQuery(
        model: .mackieControl,
        serial: MCUHandshake.defaultSerial,
        challenge: MCUHandshake.defaultChallenge
      )
    )
    #expect(await waitUntil { port.sentMCUFrames.contains(expectedConnectionQuery) })

    let response = try MCUHandshake.computeChallengeResponse(MCUHandshake.defaultChallenge)
    let reply = try MCUCodec.encode(
      .hostConnectionReply(
        model: .mackieControl,
        serial: MCUHandshake.defaultSerial,
        response: response
      )
    )
    let versionRequest = try MCUCodec.encode(.firmwareVersionRequest(model: .mackieControl))
    port.yieldInbound([reply, versionRequest])

    let expectedConfirm = try MCUCodec.encode(
      .hostConnectionConfirmation(model: .mackieControl, serial: MCUHandshake.defaultSerial)
    )
    let expectedVersionReply = try MCUCodec.encode(
      .firmwareVersionReply(model: .mackieControl, version: MCUHandshake.defaultFirmwareVersion)
    )
    #expect(
      await waitUntil {
        port.sentMCUFrames.contains(expectedConfirm)
          && port.sentMCUFrames.contains(expectedVersionReply)
      }
    )

    let state = await controller.stateSnapshot()
    #expect(state.surfaceBound == true)
    #expect(state.handshakeConfirmed == true)

    port.yieldInbound([reply])
    #expect(
      await waitUntil {
        port.sentMCUFrames.filter { $0 == expectedConfirm }.count == 2
      }
    )
    #expect(await controller.stateSnapshot().handshakeConfirmed == true)

    let wrongModelReply = try MCUCodec.encode(
      .hostConnectionReply(
        model: .logicControl,
        serial: MCUHandshake.defaultSerial,
        response: response
      )
    )
    let wrongModelError = try MCUCodec.encode(
      .hostConnectionError(model: .logicControl, serial: MCUHandshake.defaultSerial)
    )
    port.yieldInbound([wrongModelReply])
    #expect(await waitUntil { port.sentMCUFrames.contains(wrongModelError) })
    #expect(await controller.stateSnapshot().handshakeConfirmed == false)
    await controller.shutdown()
  }

  @Test(
    "rejects invalid or unsolicited handshake replies with 0x04 error and keeps unconfirmed on send failure"
  )
  func handshakeRejectionAndSendFailure() async throws {
    let port = MockMIDITransportPort()
    let controller = TransportController(
      port: port,
      confirmationTimeout: .milliseconds(100),
      announceOnStart: true
    )
    await controller.start()

    let expectedStartupQuery = try MCUCodec.encode(
      .hostConnectionQuery(
        model: .mackieControl,
        serial: MCUHandshake.defaultSerial,
        challenge: MCUHandshake.defaultChallenge
      )
    )
    #expect(port.sentMCUFrames.contains(expectedStartupQuery))

    let wrongReply = try MCUCodec.encode(
      .hostConnectionReply(
        model: .mackieControl,
        serial: MCUHandshake.defaultSerial,
        response: [0x00, 0x00, 0x00, 0x00]
      )
    )
    port.yieldInbound([wrongReply])

    let expectedError = try MCUCodec.encode(
      .hostConnectionError(model: .mackieControl, serial: MCUHandshake.defaultSerial)
    )
    #expect(await waitUntil { port.sentMCUFrames.contains(expectedError) })
    #expect(await controller.stateSnapshot().handshakeConfirmed == false)

    let validResponse = try MCUHandshake.computeChallengeResponse(MCUHandshake.defaultChallenge)
    let unsolicitedReply = try MCUCodec.encode(
      .hostConnectionReply(
        model: .mackieControl,
        serial: MCUHandshake.defaultSerial,
        response: validResponse
      )
    )
    port.yieldInbound([unsolicitedReply])
    #expect(
      await waitUntil {
        port.sentMCUFrames.filter { $0 == expectedError }.count == 2
      }
    )
    #expect(await controller.stateSnapshot().handshakeConfirmed == false)

    port.yieldInbound([try MCUCodec.encode(.deviceQuery(model: .mackieControl))])
    #expect(
      await waitUntil {
        port.sentMCUFrames.filter { $0 == expectedStartupQuery }.count == 2
      }
    )

    port.setOnSendMCU { frames in
      if frames.contains(where: {
        if case .hostConnectionConfirmation = MCUCodec.decodeInbound($0) { return true }
        return false
      }) {
        throw MockSendError()
      }
    }
    port.yieldInbound([unsolicitedReply])
    let expectedConfirm = try MCUCodec.encode(
      .hostConnectionConfirmation(model: .mackieControl, serial: MCUHandshake.defaultSerial)
    )
    #expect(await waitUntil { port.sentMCUFrames.contains(expectedConfirm) })
    #expect(await controller.stateSnapshot().handshakeConfirmed == false)

    await controller.shutdown()
  }

  @Test(
    "play reports confirmed when Logic echoes Play LED, dispatched when silent, and throws when cancelled pre-dispatch"
  )
  func playConfirmedUnconfirmedAndCancelled() async throws {
    let silentPort = MockMIDITransportPort()
    let silentController = TransportController(
      port: silentPort,
      confirmationTimeout: .milliseconds(30)
    )
    await silentController.start()
    let silentOutcome = try await silentController.play()
    #expect(silentOutcome.status == .dispatched)
    #expect(silentOutcome.dispatched == true)
    #expect(silentOutcome.observed.surfaceBound == false)
    #expect(!silentOutcome.warnings.isEmpty)
    #expect(silentPort.sentMCUFrames == MCUCodec.encodeButtonTap(.play))

    let inFlightPlay = Task {
      try await silentController.play()
    }
    let queuedCancelledPlay = Task {
      try? await Task.sleep(for: .milliseconds(5))
      return try await silentController.play()
    }
    queuedCancelledPlay.cancel()
    _ = try await inFlightPlay.value
    do {
      _ = try await queuedCancelledPlay.value
      Issue.record("Expected CancellationError when task cancelled before dispatch")
    } catch is CancellationError {
      #expect(silentPort.sentMCUFrames.count == 4)
    }
    await silentController.shutdown()

    let livePort = MockMIDITransportPort()
    livePort.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F))
      {
        livePort.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F),
          .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x00),
        ])
      }
    }
    let liveController = TransportController(
      port: livePort,
      confirmationTimeout: .milliseconds(200)
    )
    await liveController.start()
    let liveOutcome = try await liveController.play()
    #expect(liveOutcome.status == .confirmed)
    #expect(liveOutcome.observed.surfaceBound == true)
    #expect(liveOutcome.observed.playLED == .on)
    #expect(liveOutcome.warnings.isEmpty)
    await liveController.shutdown()
  }

  @Test(
    "stop serializes concurrent calls, requires play and record off, and preserves double-Stop guard"
  )
  func stopSerializationAndGuard() async throws {
    let port = MockMIDITransportPort()
    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F))
      {
        Task {
          try? await Task.sleep(for: .milliseconds(30))
          port.yieldInbound([
            .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x00),
            .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x00),
            .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F),
          ])
        }
      }
    }
    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(250))
    await controller.start()

    port.yieldInbound([
      .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F),
      .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x00),
    ])
    #expect(await waitUntil { await controller.stateSnapshot().playLED == .on })

    async let firstStop = controller.stop(force: false)
    async let secondStop = controller.stop(force: false)
    let outcomes = try await [firstStop, secondStop]

    #expect(outcomes.filter { $0.status == .confirmed }.count == 1)
    #expect(outcomes.filter { $0.status == .alreadyInState }.count == 1)
    #expect(port.sentMCUFrames == MCUCodec.encodeButtonTap(.stop))

    let forced = try await controller.stop(force: true)
    #expect(forced.dispatched == true)
    #expect(port.sentMCUFrames.count == 4)

    port.setOnSendMCU(nil)
    let unconfirmedPlay = try await controller.play()
    #expect(unconfirmedPlay.status == .dispatched)

    port.yieldInbound([
      .noteOn(channel: 0, note: MCUTransportButton.cycle.rawValue, velocity: 0x7F)
    ])
    #expect(await waitUntil { await controller.stateSnapshot().cycleLED == .on })

    let stopAfterUnconfirmedPlayAndCycle = try await controller.stop(force: false)
    #expect(stopAfterUnconfirmedPlayAndCycle.dispatched == true)
    #expect(stopAfterUnconfirmedPlayAndCycle.status == .dispatched)

    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F))
      {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x00)
        ])
      }
    }
    let stopWithRedundantPlayOffOnly = try await controller.stop(force: false)
    #expect(stopWithRedundantPlayOffOnly.dispatched == true)
    #expect(stopWithRedundantPlayOffOnly.status == .dispatched)

    port.setOnSendMCU(nil)
    let followUpStopStillDispatches = try await controller.stop(force: false)
    #expect(followUpStopStillDispatches.dispatched == true)
    #expect(followUpStopStillDispatches.status == .dispatched)

    port.yieldInbound([
      .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F),
      .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x00),
    ])
    #expect(await waitUntil { await controller.stateSnapshot().playLED == .on })

    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F))
      {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.stop.rawValue, velocity: 0x7F),
          .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x00),
          .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x00),
        ])
      }
    }
    let reverseOrderStop = try await controller.stop(force: false)
    #expect(reverseOrderStop.status == .confirmed)
    await controller.shutdown()
  }

  @Test("record warns on Replace LED, keeps flashing unconfirmed, and confirms on solid Record LED")
  func recordReplaceAndFlashingVsSolid() async throws {
    let port = MockMIDITransportPort()
    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x7F)
      ) {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x01)
        ])
      }
    }
    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(60))
    await controller.start()

    port.yieldInbound([
      .noteOn(channel: 0, note: MCUTransportButton.replace.rawValue, velocity: 0x7F)
    ])
    #expect(await waitUntil { await controller.stateSnapshot().replaceLED == .on })

    let flashingOutcome = try await controller.record()
    #expect(flashingOutcome.status == .dispatched)
    #expect(flashingOutcome.observed.recordLED == .flashing)
    #expect(flashingOutcome.warnings.contains(where: { $0.contains("Replace") }))
    #expect(flashingOutcome.warnings.contains(where: { $0.contains("flashing") }))

    port.setOnSendMCU { frames in
      if frames.contains(
        .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x7F)
      ) {
        port.yieldInbound([
          .noteOn(channel: 0, note: MCUTransportButton.record.rawValue, velocity: 0x7F)
        ])
      }
    }

    let solidOutcome = try await controller.record()
    #expect(solidOutcome.status == .confirmed)
    #expect(solidOutcome.observed.recordLED == .on)
    await controller.shutdown()
  }

  @Test(
    "locate requires full SMPTE target match, rejects partial or mismatched ticks, and reports already_in_state"
  )
  func locateExactTargetAndNegativeCases() async throws {
    let port = MockMIDITransportPort()
    let controller = TransportController(port: port, confirmationTimeout: .milliseconds(80))
    await controller.start()

    let target = try SMPTEPosition.parse("01:02:03:04", frameRate: .fps25)

    port.setOnSendSync { _ in
      port.yieldInbound([
        .noteOn(channel: 0, note: MCUModeLED.smpte.rawValue, velocity: 0x7F),
        .controlChange(channel: 0, controller: 0x40, value: 0x34),
      ])
    }
    let partialOutcome = try await controller.locate(smpte: target, protocol: .mtc)
    #expect(partialOutcome.status == .dispatched)
    #expect(partialOutcome.observed.timecodeText == "?????????4")
    #expect(partialOutcome.warnings.contains(where: { $0.contains("1/10 digits received") }))

    port.setOnSendSync { _ in
      if let frames = try? smpteDisplayFrames("  01020309") {
        port.yieldInbound(frames)
      }
    }
    let wrongPositionOutcome = try await controller.locate(smpte: target, protocol: .mtc)
    #expect(wrongPositionOutcome.status == .dispatched)
    #expect(wrongPositionOutcome.observed.timecodeText == "  01020309")

    port.setOnSendSync { _ in
      if let frames = try? smpteDisplayFrames("  01020304") {
        port.yieldInbound(frames)
      }
    }
    let matchedOutcome = try await controller.locate(smpte: target, protocol: .mtc)
    #expect(matchedOutcome.status == .confirmed)
    #expect(matchedOutcome.surface == "mtc_full_frame")
    #expect(matchedOutcome.target == "01:02:03:04")
    #expect(port.sentSyncFrames.last == (try TimecodeLocateCodec.encodeMTCFullFrame(target)))

    let samePositionOutcome = try await controller.locate(smpte: target, protocol: .mtc)
    #expect(samePositionOutcome.status == .alreadyInState)
    #expect(samePositionOutcome.dispatched == false)

    let unconfirmedOtherTarget = try SMPTEPosition.parse("01:02:03:07", frameRate: .fps25)
    port.setOnSendSync { _ in
      port.yieldInbound([
        .controlChange(channel: 0, controller: 0x47, value: 0x30)
      ])
    }
    let unconfirmedLocate = try await controller.locate(
      smpte: unconfirmedOtherTarget,
      protocol: .mtc
    )
    #expect(unconfirmedLocate.status == .dispatched)
    #expect(unconfirmedLocate.dispatched == true)

    port.setOnSendSync(nil)
    let backToTargetAfterUnconfirmed = try await controller.locate(smpte: target, protocol: .mtc)
    #expect(backToTargetAfterUnconfirmed.dispatched == true)

    let mmcTarget = try SMPTEPosition.parse("01:02:03:05.25", frameRate: .fps25)
    port.setOnSendSync { _ in
      if let frames = try? smpteDisplayFrames("  01020305") {
        port.yieldInbound(frames)
      }
    }
    let mmcOutcome = try await controller.locate(smpte: mmcTarget, protocol: .mmc)
    #expect(mmcOutcome.status == .dispatched)
    #expect(mmcOutcome.dispatched == true)
    #expect(mmcOutcome.surface == "mmc_locate")
    #expect(mmcOutcome.warnings.contains(where: { $0.contains("subframes") }))
    #expect(port.sentSyncFrames.last == (try TimecodeLocateCodec.encodeMMCLocate(mmcTarget)))

    #expect(await waitUntil { await controller.stateSnapshot().timecodeText == "  01020305" })
    let wholeFrameAtSameSecond = try SMPTEPosition.parse("01:02:03:05", frameRate: .fps25)
    port.setOnSendSync(nil)
    let notSkippedAfterFractional = try await controller.locate(
      smpte: wholeFrameAtSameSecond,
      protocol: .mtc
    )
    #expect(notSkippedAfterFractional.dispatched == true)

    let wholeFrameMMC = try SMPTEPosition.parse("01:02:03:06", frameRate: .fps25)
    port.setOnSendSync { _ in
      if let frames = try? smpteDisplayFrames("  01020306") {
        port.yieldInbound(frames)
      }
    }
    let wholeFrameMMCOutcome = try await controller.locate(smpte: wholeFrameMMC, protocol: .mmc)
    #expect(wholeFrameMMCOutcome.status == .confirmed)
    #expect(wholeFrameMMCOutcome.surface == "mmc_locate")

    port.yieldInbound([
      .noteOn(channel: 0, note: MCUModeLED.beats.rawValue, velocity: 0x7F)
    ])
    #expect(await waitUntil { await controller.stateSnapshot().displayMode == .beats })
    #expect(await controller.stateSnapshot().timecodeCellsReceived == 0)

    port.setOnSendSync { _ in
      port.yieldInbound([
        .noteOn(channel: 0, note: MCUModeLED.smpte.rawValue, velocity: 0x7F)
      ])
    }
    let modeOnlyOutcome = try await controller.locate(smpte: wholeFrameMMC, protocol: .mtc)
    #expect(modeOnlyOutcome.status == .dispatched)

    await controller.shutdown()
  }
}
