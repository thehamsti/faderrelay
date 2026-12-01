import Foundation

public struct TransportEndpointNames: Equatable, Sendable, Codable {
  public let mcuSource: String
  public let mcuDestination: String
  public let syncSource: String

  public init(
    mcuSource: String = "FaderRelay MCU",
    mcuDestination: String = "FaderRelay MCU",
    syncSource: String = "FaderRelay Sync"
  ) {
    self.mcuSource = mcuSource
    self.mcuDestination = mcuDestination
    self.syncSource = syncSource
  }
}

public protocol MIDITransportPort: Sendable {
  var endpointNames: TransportEndpointNames { get }
  var inboundMCUFrames: AsyncStream<MIDIFrame> { get }

  func sendMCU(_ frames: [MIDIFrame]) async throws
  func sendSync(_ frames: [MIDIFrame]) async throws
  func close() async
}

public enum TempoStatus: String, Equatable, Sendable, Codable {
  case confirmed
  case unsupported
  case invalidArgument = "invalid_argument"
  case permissionRequired = "permission_required"
  case failed
}

public struct TempoResult: Equatable, Sendable, Codable {
  public let status: TempoStatus
  public let dispatched: Bool
  public let bpm: Double?
  public let surface: String
  public let code: String?
  public let message: String

  public init(
    status: TempoStatus,
    dispatched: Bool = false,
    bpm: Double? = nil,
    surface: String,
    code: String? = nil,
    message: String
  ) {
    self.status = status
    self.dispatched = dispatched
    self.bpm = bpm
    self.surface = surface
    self.code = code
    self.message = message
  }

  public var isError: Bool {
    status != .confirmed
  }
}

public protocol TempoService: Sendable {
  func getTempo() async -> TempoResult
  func setTempo(bpm: Double) async -> TempoResult
}

public struct UnsupportedMIDITempoService: TempoService {
  public static let supportedBPMRange: ClosedRange<Double> = 5.0...999.0

  public init() {}

  public func getTempo() async -> TempoResult {
    TempoResult(
      status: .unsupported,
      dispatched: false,
      bpm: nil,
      surface: "midi",
      code: "midi_tempo_unsupported",
      message:
        "CoreMIDI/MCU/MMC cannot read Logic Pro project tempo. Opt-in Accessibility tempo readback is planned for ADR 0003."
    )
  }

  public func setTempo(bpm: Double) async -> TempoResult {
    guard bpm.isFinite, Self.supportedBPMRange.contains(bpm) else {
      return TempoResult(
        status: .invalidArgument,
        dispatched: false,
        bpm: nil,
        surface: "midi",
        code: "invalid_argument",
        message:
          "Tempo must be a finite number between \(Self.supportedBPMRange.lowerBound) and \(Self.supportedBPMRange.upperBound) BPM."
      )
    }

    return TempoResult(
      status: .unsupported,
      dispatched: false,
      bpm: nil,
      surface: "midi",
      code: "midi_tempo_unsupported",
      message:
        "CoreMIDI/MCU/MMC cannot set Logic Pro project tempo. Opt-in Accessibility tempo control is planned for ADR 0003."
    )
  }
}

public struct TransportStateSnapshot: Equatable, Sendable, Codable {
  public let surfaceBound: Bool
  public let handshakeConfirmed: Bool
  public let playLED: MCULEDState
  public let stopLED: MCULEDState
  public let recordLED: MCULEDState
  public let cycleLED: MCULEDState
  public let replaceLED: MCULEDState
  public let displayMode: MCUTimecodeMode
  public let timecodeText: String?
  public let timecodeCellsReceived: Int
  public let assignmentText: String?
  public let lastFeedbackAgeMs: Int?
  public let endpoints: TransportEndpointNames

  public init(
    surfaceBound: Bool,
    handshakeConfirmed: Bool,
    playLED: MCULEDState,
    stopLED: MCULEDState,
    recordLED: MCULEDState,
    cycleLED: MCULEDState,
    replaceLED: MCULEDState,
    displayMode: MCUTimecodeMode,
    timecodeText: String?,
    timecodeCellsReceived: Int,
    assignmentText: String?,
    lastFeedbackAgeMs: Int?,
    endpoints: TransportEndpointNames
  ) {
    self.surfaceBound = surfaceBound
    self.handshakeConfirmed = handshakeConfirmed
    self.playLED = playLED
    self.stopLED = stopLED
    self.recordLED = recordLED
    self.cycleLED = cycleLED
    self.replaceLED = replaceLED
    self.displayMode = displayMode
    self.timecodeText = timecodeText
    self.timecodeCellsReceived = timecodeCellsReceived
    self.assignmentText = assignmentText
    self.lastFeedbackAgeMs = lastFeedbackAgeMs
    self.endpoints = endpoints
  }
}

public enum TransportActionStatus: String, Equatable, Sendable, Codable {
  case confirmed
  case alreadyInState = "already_in_state"
  case dispatched
}

public struct TransportActionOutcome: Equatable, Sendable, Codable {
  public let status: TransportActionStatus
  public let dispatched: Bool
  public let surface: String
  public let target: String?
  public let warnings: [String]
  public let observed: TransportStateSnapshot

  public init(
    status: TransportActionStatus,
    dispatched: Bool,
    surface: String,
    target: String? = nil,
    warnings: [String] = [],
    observed: TransportStateSnapshot
  ) {
    self.status = status
    self.dispatched = dispatched
    self.surface = surface
    self.target = target
    self.warnings = warnings
    self.observed = observed
  }
}

public actor TransportController {
  private struct PendingHandshake {
    let id: UUID
    let model: MCUModelID
    let serial: [UInt8]
    let challenge: [UInt8]
  }

  private struct FeedbackWaiter {
    let predicate: @Sendable (MCUMessage, TransportStateSnapshot, MCUTimecodeDisplay, Bool) -> Bool
    var matched: Bool = false
    var continuation: CheckedContinuation<Bool, Never>?
  }

  private let port: any MIDITransportPort
  private let modelID: MCUModelID
  private let serial: [UInt8]
  private let challenge: [UInt8]
  private let firmwareVersion: [UInt8]
  private let confirmationTimeout: Duration
  private let announceOnStart: Bool
  private let clock = ContinuousClock()

  private var listenerTask: Task<Void, Never>?
  private var surfaceBound = false
  private var confirmedHandshakeModel: MCUModelID?
  private var pendingHandshake: PendingHandshake?
  private var stopGuardValid = false
  private var stopCommandInFlight = false
  private var sawStopOnDuringStop = false
  private var confirmedWholeFramePosition: SMPTEPosition?
  private var transportLEDs: [MCUTransportButton: MCULEDState] = [:]
  private var display = MCUTimecodeDisplay()
  private var lastFeedbackInstant: ContinuousClock.Instant?
  private var waiters: [UUID: FeedbackWaiter] = [:]

  private var commandInFlight = false
  private var commandQueue: [CheckedContinuation<Void, Never>] = []

  public init(
    port: any MIDITransportPort,
    modelID: MCUModelID = .mackieControl,
    serial: [UInt8] = MCUHandshake.defaultSerial,
    challenge: [UInt8] = MCUHandshake.defaultChallenge,
    firmwareVersion: [UInt8] = MCUHandshake.defaultFirmwareVersion,
    confirmationTimeout: Duration = .milliseconds(500),
    announceOnStart: Bool = false
  ) {
    self.port = port
    self.modelID = modelID
    self.serial = serial
    self.challenge = challenge
    self.firmwareVersion = firmwareVersion
    self.confirmationTimeout = confirmationTimeout
    self.announceOnStart = announceOnStart
  }

  public func start() async {
    guard listenerTask == nil else { return }
    let stream = port.inboundMCUFrames
    listenerTask = Task { [weak self] in
      for await frame in stream {
        guard let self else { break }
        await self.handleInboundFrame(frame)
      }
    }
    if announceOnStart {
      await sendHostConnectionQuery(model: modelID)
    }
  }

  public func shutdown() async {
    listenerTask?.cancel()
    listenerTask = nil
    let pending = waiters.values
    waiters.removeAll()
    for waiter in pending {
      waiter.continuation?.resume(returning: false)
    }
    let queued = commandQueue
    commandQueue.removeAll()
    commandInFlight = false
    for continuation in queued {
      continuation.resume()
    }
    await port.close()
  }

  public func stateSnapshot() -> TransportStateSnapshot {
    let ageMs: Int?
    if let lastFeedbackInstant {
      let elapsed = lastFeedbackInstant.duration(to: clock.now)
      let milliseconds =
        elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
      ageMs = Int(max(0, milliseconds))
    } else {
      ageMs = nil
    }

    return TransportStateSnapshot(
      surfaceBound: surfaceBound,
      handshakeConfirmed: confirmedHandshakeModel != nil,
      playLED: transportLEDs[.play] ?? .off,
      stopLED: transportLEDs[.stop] ?? .off,
      recordLED: transportLEDs[.record] ?? .off,
      cycleLED: transportLEDs[.cycle] ?? .off,
      replaceLED: transportLEDs[.replace] ?? .off,
      displayMode: display.mode,
      timecodeText: display.formattedTimecode,
      timecodeCellsReceived: display.receivedTimecodeDigitCount,
      assignmentText: display.formattedAssignment,
      lastFeedbackAgeMs: ageMs,
      endpoints: port.endpointNames
    )
  }

  public func play() async throws -> TransportActionOutcome {
    try await withSerializedCommand {
      try Task.checkCancellation()
      let frames = MCUCodec.encodeButtonTap(.play)
      stopGuardValid = false
      confirmedWholeFramePosition = nil
      let waitResult = try await sendAndAwaitFeedback(
        send: { try await self.port.sendMCU(frames) },
        matching: { message, snapshot, _, _ in
          if case .transportLED(.play, .on) = message, snapshot.playLED == .on {
            return true
          }
          return false
        }
      )

      let snapshot = stateSnapshot()
      var warnings: [String] = []
      if waitResult.cancelled {
        warnings.append("Confirmation wait cancelled after MIDI Play command was dispatched.")
      }
      if !snapshot.surfaceBound {
        warnings.append(
          "No inbound MCU feedback received from Logic Pro yet; verify Mackie Control setup."
        )
      }

      return TransportActionOutcome(
        status: waitResult.matched ? .confirmed : .dispatched,
        dispatched: true,
        surface: "mcu",
        warnings: warnings,
        observed: snapshot
      )
    }
  }

  public func stop(force: Bool = false) async throws -> TransportActionOutcome {
    try await withSerializedCommand {
      try Task.checkCancellation()
      if !force, stopGuardValid,
        transportLEDs[.stop] == .on,
        (transportLEDs[.play] ?? .off) == .off,
        (transportLEDs[.record] ?? .off) == .off
      {
        return TransportActionOutcome(
          status: .alreadyInState,
          dispatched: false,
          surface: "mcu",
          warnings: [
            "Transport already reports stopped; skipped duplicate Stop to avoid jumping playhead to bar 1. Pass force=true to send anyway."
          ],
          observed: stateSnapshot()
        )
      }

      let frames = MCUCodec.encodeButtonTap(.stop)
      confirmedWholeFramePosition = nil
      stopCommandInFlight = true
      sawStopOnDuringStop = false
      defer {
        stopCommandInFlight = false
        sawStopOnDuringStop = false
      }
      let waitResult = try await sendAndAwaitFeedback(
        send: { try await self.port.sendMCU(frames) },
        matching: { message, snapshot, _, sawStopOn in
          let isStopped =
            snapshot.stopLED == .on && snapshot.playLED == .off && snapshot.recordLED == .off
          switch message {
          case .transportLED(.stop, .on):
            return isStopped
          case .transportLED(.play, .off), .transportLED(.record, .off):
            return sawStopOn && isStopped
          default:
            return false
          }
        }
      )

      let snapshot = stateSnapshot()
      var warnings: [String] = []
      if waitResult.cancelled {
        warnings.append("Confirmation wait cancelled after MIDI Stop command was dispatched.")
      }
      if !snapshot.surfaceBound {
        warnings.append(
          "No inbound MCU feedback received from Logic Pro yet; verify Mackie Control setup."
        )
      }

      return TransportActionOutcome(
        status: waitResult.matched ? .confirmed : .dispatched,
        dispatched: true,
        surface: "mcu",
        warnings: warnings,
        observed: snapshot
      )
    }
  }

  public func record() async throws -> TransportActionOutcome {
    try await withSerializedCommand {
      try Task.checkCancellation()
      var warnings: [String] = []
      if transportLEDs[.replace] == .on {
        warnings.append(
          "Logic Pro Replace mode LED is active; recording may overwrite existing material."
        )
      }

      let frames = MCUCodec.encodeButtonTap(.record)
      stopGuardValid = false
      confirmedWholeFramePosition = nil
      let waitResult = try await sendAndAwaitFeedback(
        send: { try await self.port.sendMCU(frames) },
        matching: { message, snapshot, _, _ in
          if case .transportLED(.record, .on) = message, snapshot.recordLED == .on {
            return true
          }
          return false
        }
      )

      let snapshot = stateSnapshot()
      if waitResult.cancelled {
        warnings.append("Confirmation wait cancelled after MIDI Record command was dispatched.")
      }
      if !waitResult.matched, snapshot.recordLED == .flashing {
        warnings.append(
          "Record LED is flashing (armed or count-in), not solid; active recording is not yet confirmed."
        )
      }
      if !snapshot.surfaceBound {
        warnings.append(
          "No inbound MCU feedback received from Logic Pro yet; verify Mackie Control setup."
        )
      }

      return TransportActionOutcome(
        status: waitResult.matched ? .confirmed : .dispatched,
        dispatched: true,
        surface: "mcu",
        warnings: warnings,
        observed: snapshot
      )
    }
  }

  public func locate(
    smpte position: SMPTEPosition,
    protocol locateProtocol: LocateProtocol = .mtc
  ) async throws -> TransportActionOutcome {
    try await withSerializedCommand {
      try Task.checkCancellation()
      let surfaceName = locateProtocol == .mtc ? "mtc_full_frame" : "mmc_locate"
      let hasSubframes = position.subframes != 0

      let isStopped =
        (transportLEDs[.play] ?? .off) == .off
        && (transportLEDs[.record] ?? .off) == .off
      if !hasSubframes, isStopped, confirmedWholeFramePosition == position,
        display.matchesSMPTE(position)
      {
        return TransportActionOutcome(
          status: .alreadyInState,
          dispatched: false,
          surface: surfaceName,
          target: position.formattedString,
          warnings: [],
          observed: stateSnapshot()
        )
      }

      let frame = try TimecodeLocateCodec.encodeLocate(position, protocol: locateProtocol)
      var warnings: [String] = []
      if locateProtocol == .mtc, hasSubframes {
        warnings.append(
          "MTC Full Frame does not encode subframes; fractional subframes were omitted. Use protocol='mmc' to include subframes."
        )
      }

      confirmedWholeFramePosition = nil

      if locateProtocol == .mmc, hasSubframes {
        try await port.sendSync([frame])
        warnings.append(
          "MMC Locate with subframes was dispatched; MCU's 7-segment display cannot verify fractional subframes."
        )
        return TransportActionOutcome(
          status: .dispatched,
          dispatched: true,
          surface: surfaceName,
          target: position.formattedString,
          warnings: warnings,
          observed: stateSnapshot()
        )
      }

      let waitResult = try await sendAndAwaitFeedback(
        send: { try await self.port.sendSync([frame]) },
        matching: { message, snapshot, currentDisplay, _ in
          switch message {
          case .timecodeDigit, .timecodeSysEx:
            let stopped = snapshot.playLED == .off && snapshot.recordLED == .off
            return stopped && currentDisplay.matchesSMPTE(position)
          default:
            return false
          }
        }
      )

      var confirmed = waitResult.matched
      if confirmed {
        let settleDelay = min(confirmationTimeout, .milliseconds(20))
        if settleDelay > .zero {
          try? await Task.sleep(for: settleDelay)
        }
        let stillStopped =
          (transportLEDs[.play] ?? .off) == .off && (transportLEDs[.record] ?? .off) == .off
        confirmed = stillStopped && display.matchesSMPTE(position)
      }

      if confirmed, !hasSubframes {
        confirmedWholeFramePosition = position
      }

      let snapshot = stateSnapshot()
      if waitResult.cancelled {
        warnings.append("Confirmation wait cancelled after locate message was dispatched.")
      }
      if !confirmed {
        if snapshot.playLED != .off || snapshot.recordLED != .off {
          warnings.append(
            "Transport is running; locate target cannot be confirmed from a moving SMPTE display."
          )
        } else if snapshot.displayMode != .smpte {
          warnings.append(
            "MCU display is in \(snapshot.displayMode.rawValue) mode rather than smpte; locate target could not be confirmed."
          )
        } else if snapshot.timecodeCellsReceived < MCUTimecodeDisplay.timecodeDigitCount {
          warnings.append(
            "MCU display is in smpte mode with only \(snapshot.timecodeCellsReceived)/\(MCUTimecodeDisplay.timecodeDigitCount) digits received; exact SMPTE target could not be confirmed."
          )
        } else {
          let protocolHint =
            locateProtocol == .mtc
            ? "MTC Full Frame locate requires Logic Pro Project Settings > Synchronization > MIDI > Listen to MIDI Machine Control (MMC) Input (which also enables incoming MTC Full Frame locate)"
            : "MMC Locate requires Logic Pro Project Settings > Synchronization > MIDI > Listen to MIDI Machine Control (MMC) Input"
          warnings.append(
            "\(protocolHint); exact SMPTE target could not be confirmed from the 10-digit MCU display."
          )
        }
      }

      return TransportActionOutcome(
        status: confirmed ? .confirmed : .dispatched,
        dispatched: true,
        surface: surfaceName,
        target: position.formattedString,
        warnings: warnings,
        observed: snapshot
      )
    }
  }

  private func withSerializedCommand<T: Sendable>(
    _ operation: () async throws -> T
  ) async throws -> T {
    if commandInFlight {
      await withCheckedContinuation { continuation in
        commandQueue.append(continuation)
      }
    }
    commandInFlight = true
    defer {
      if commandQueue.isEmpty {
        commandInFlight = false
      } else {
        let next = commandQueue.removeFirst()
        next.resume()
      }
    }
    return try await operation()
  }

  private struct FeedbackWaitResult {
    let matched: Bool
    let cancelled: Bool
  }

  private func sendAndAwaitFeedback(
    send: () async throws -> Void,
    matching predicate:
      @escaping @Sendable (MCUMessage, TransportStateSnapshot, MCUTimecodeDisplay, Bool)
      -> Bool
  ) async throws -> FeedbackWaitResult {
    try Task.checkCancellation()
    guard confirmationTimeout > .zero else {
      try await send()
      return FeedbackWaitResult(matched: false, cancelled: false)
    }

    let waiterID = UUID()
    waiters[waiterID] = FeedbackWaiter(predicate: predicate)

    do {
      try await send()
    } catch {
      waiters.removeValue(forKey: waiterID)
      throw error
    }

    if let existing = waiters[waiterID], existing.matched {
      waiters.removeValue(forKey: waiterID)
      return FeedbackWaitResult(matched: true, cancelled: false)
    }

    if Task.isCancelled {
      waiters.removeValue(forKey: waiterID)
      return FeedbackWaitResult(matched: false, cancelled: true)
    }

    let timeout = confirmationTimeout
    let timeoutTask = Task { [weak self] in
      do {
        try await Task.sleep(for: timeout)
      } catch {
        return
      }
      await self?.expireWaiter(id: waiterID)
    }

    let matched = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard var waiter = waiters[waiterID] else {
          continuation.resume(returning: false)
          return
        }
        if waiter.matched {
          waiters.removeValue(forKey: waiterID)
          continuation.resume(returning: true)
        } else {
          waiter.continuation = continuation
          waiters[waiterID] = waiter
        }
      }
    } onCancel: {
      Task { [weak self] in
        await self?.expireWaiter(id: waiterID)
      }
    }

    timeoutTask.cancel()
    return FeedbackWaitResult(matched: matched, cancelled: Task.isCancelled && !matched)
  }

  private func expireWaiter(id: UUID) {
    guard let waiter = waiters[id] else { return }
    if waiter.matched, waiter.continuation == nil {
      return
    }
    waiters.removeValue(forKey: id)
    waiter.continuation?.resume(returning: waiter.matched)
  }

  private func sendHostConnectionQuery(model: MCUModelID) async {
    guard
      let query = try? MCUCodec.encode(
        .hostConnectionQuery(model: model, serial: serial, challenge: challenge)
      )
    else {
      return
    }
    let attempt = PendingHandshake(id: UUID(), model: model, serial: serial, challenge: challenge)
    pendingHandshake = attempt
    do {
      try await port.sendMCU([query])
    } catch {
      if pendingHandshake?.id == attempt.id {
        pendingHandshake = nil
        confirmedHandshakeModel = nil
      }
    }
  }

  private func handleInboundFrame(_ frame: MIDIFrame) async {
    guard let message = MCUCodec.decodeInbound(frame) else {
      return
    }

    surfaceBound = true
    lastFeedbackInstant = clock.now

    switch message {
    case .deviceQuery(let queriedModel):
      await sendHostConnectionQuery(model: queriedModel)

    case .hostConnectionReply(let repliedModel, let repliedSerial, let response):
      let activeChallenge = pendingHandshake?.challenge ?? challenge
      let expectedResponse = try? MCUHandshake.computeChallengeResponse(activeChallenge)
      let matchesPending =
        if let pending = pendingHandshake {
          pending.model == repliedModel && pending.serial == repliedSerial
        } else if let confirmedModel = confirmedHandshakeModel {
          confirmedModel == repliedModel && repliedSerial == serial
        } else {
          false
        }
      let isValidReply = matchesPending && expectedResponse == response

      if isValidReply {
        pendingHandshake = nil
        if let confirmation = try? MCUCodec.encode(
          .hostConnectionConfirmation(model: repliedModel, serial: repliedSerial)
        ) {
          do {
            try await port.sendMCU([confirmation])
            confirmedHandshakeModel = repliedModel
          } catch {
            confirmedHandshakeModel = nil
          }
        }
      } else {
        pendingHandshake = nil
        confirmedHandshakeModel = nil
        if let errorFrame = try? MCUCodec.encode(
          .hostConnectionError(model: repliedModel, serial: repliedSerial)
        ) {
          try? await port.sendMCU([errorFrame])
        }
      }

    case .firmwareVersionRequest(let queriedModel):
      if let reply = try? MCUCodec.encode(
        .firmwareVersionReply(model: queriedModel, version: firmwareVersion)
      ) {
        try? await port.sendMCU([reply])
      }

    case .transportLED(let button, let state):
      let previous = transportLEDs[button] ?? .off
      transportLEDs[button] = state
      if stopCommandInFlight, button == .stop, state == .on {
        sawStopOnDuringStop = true
      }
      if button == .stop || button == .play || button == .record {
        let isStopped =
          transportLEDs[.stop] == .on
          && (transportLEDs[.play] ?? .off) == .off
          && (transportLEDs[.record] ?? .off) == .off
        if isStopped, previous != state || sawStopOnDuringStop {
          stopGuardValid = true
        } else if !isStopped {
          stopGuardValid = false
        }
      }

    case .modeLED(let led, let state):
      let previousMode = display.mode
      display.applyModeLED(led, state: state)
      if display.mode != previousMode {
        confirmedWholeFramePosition = nil
      }

    case .timecodeDigit(let indexFromRight, let cell):
      display.applyTimecodeDigit(indexFromRight: indexFromRight, cell: cell)
      if let confirmed = confirmedWholeFramePosition, !display.matchesSMPTE(confirmed) {
        confirmedWholeFramePosition = nil
      }

    case .assignmentDigit(let indexFromRight, let cell):
      display.applyAssignmentDigit(indexFromRight: indexFromRight, cell: cell)

    case .timecodeSysEx(_, let cells):
      display.applyTimecodeBulk(cells: cells)
      if let confirmed = confirmedWholeFramePosition, !display.matchesSMPTE(confirmed) {
        confirmedWholeFramePosition = nil
      }

    case .hostConnectionQuery, .hostConnectionConfirmation, .hostConnectionError,
      .firmwareVersionReply:
      break
    }

    let snapshot = stateSnapshot()
    let currentDisplay = display
    let sawStopOn = sawStopOnDuringStop
    let matchingIDs = waiters.compactMap { id, waiter in
      waiter.predicate(message, snapshot, currentDisplay, sawStopOn) ? id : nil
    }
    for id in matchingIDs {
      guard var waiter = waiters[id] else { continue }
      if let continuation = waiter.continuation {
        waiters.removeValue(forKey: id)
        continuation.resume(returning: true)
      } else {
        waiter.matched = true
        waiters[id] = waiter
      }
    }
  }
}
