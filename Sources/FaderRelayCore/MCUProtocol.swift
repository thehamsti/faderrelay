import Foundation

public enum MCUProtocolError: Error, Equatable, Sendable {
  case invalidSerialLength(expected: Int, actual: Int)
  case invalidChallengeLength(expected: Int, actual: Int)
  case invalidVersionLength(expected: Int, actual: Int)
  case invalidSevenBitValue(UInt8)
  case invalidDisplayDigitIndex(Int)
}

public enum MCUModelID: UInt8, CaseIterable, Equatable, Sendable, Codable {
  case logicControl = 0x10
  case logicControlXT = 0x11
  case mackieControl = 0x14
  case mackieControlXT = 0x15
}

public enum MCUTransportButton: UInt8, CaseIterable, Equatable, Sendable, Codable {
  case smpteBeatsToggle = 0x35
  case cycle = 0x56
  case drop = 0x57
  case replace = 0x58
  case click = 0x59
  case solo = 0x5A
  case rewind = 0x5B
  case fastForward = 0x5C
  case stop = 0x5D
  case play = 0x5E
  case record = 0x5F
}

public enum MCUModeLED: UInt8, CaseIterable, Equatable, Sendable, Codable {
  case smpte = 0x71
  case beats = 0x72
  case rudeSolo = 0x73
}

public enum MCULEDState: String, Equatable, Sendable, Codable {
  case off
  case flashing
  case on

  public static func decode(velocity: UInt8) -> MCULEDState {
    switch velocity {
    case 0x00:
      return .off
    case 0x01:
      return .flashing
    default:
      return velocity >= 0x40 ? .on : .flashing
    }
  }

  public var encodedVelocity: UInt8 {
    switch self {
    case .off:
      return 0x00
    case .flashing:
      return 0x01
    case .on:
      return 0x7F
    }
  }
}

public struct MCUSevenSegmentCell: Equatable, Sendable {
  public let character: Character
  public let hasDot: Bool

  public init(character: Character, hasDot: Bool = false) {
    self.character = character
    self.hasDot = hasDot
  }

  public static func decode(byte: UInt8) -> MCUSevenSegmentCell {
    let hasDot = (byte & 0x40) != 0
    let code = byte & 0x3F
    let ascii: UInt8 = code < 0x20 ? code + 0x40 : code
    return MCUSevenSegmentCell(
      character: Character(UnicodeScalar(ascii)),
      hasDot: hasDot
    )
  }

  public func encodeByte() throws -> UInt8 {
    guard let ascii = character.asciiValue, ascii >= 0x20, ascii <= 0x5F else {
      throw MCUProtocolError.invalidSevenBitValue(character.asciiValue ?? 0xFF)
    }
    let code: UInt8 = ascii >= 0x40 ? ascii - 0x40 : ascii
    return code | (hasDot ? 0x40 : 0x00)
  }
}

public enum MCUTimecodeMode: String, Equatable, Sendable, Codable {
  case smpte
  case beats
  case unknown
}

public struct MCUTimecodeDisplay: Equatable, Sendable {
  public static let timecodeDigitCount = 10
  public static let assignmentDigitCount = 2

  public private(set) var timecodeCells: [MCUSevenSegmentCell?]
  public private(set) var assignmentCells: [MCUSevenSegmentCell?]
  public private(set) var mode: MCUTimecodeMode

  public init() {
    self.timecodeCells = Array(repeating: nil, count: Self.timecodeDigitCount)
    self.assignmentCells = Array(repeating: nil, count: Self.assignmentDigitCount)
    self.mode = .unknown
  }

  public mutating func applyTimecodeDigit(indexFromRight: Int, cell: MCUSevenSegmentCell) {
    guard (0..<Self.timecodeDigitCount).contains(indexFromRight) else { return }
    let leftToRightIndex = (Self.timecodeDigitCount - 1) - indexFromRight
    timecodeCells[leftToRightIndex] = cell
  }

  public mutating func applyTimecodeBulk(cells: [MCUSevenSegmentCell]) {
    for (indexFromRight, cell) in cells.prefix(Self.timecodeDigitCount).enumerated() {
      applyTimecodeDigit(indexFromRight: indexFromRight, cell: cell)
    }
  }

  public mutating func applyAssignmentDigit(indexFromRight: Int, cell: MCUSevenSegmentCell) {
    guard (0..<Self.assignmentDigitCount).contains(indexFromRight) else { return }
    let leftToRightIndex = (Self.assignmentDigitCount - 1) - indexFromRight
    assignmentCells[leftToRightIndex] = cell
  }

  public mutating func applyModeLED(_ led: MCUModeLED, state: MCULEDState) {
    let previousMode = mode
    switch (led, state) {
    case (.smpte, .on):
      mode = .smpte
    case (.beats, .on):
      mode = .beats
    case (.smpte, .off) where mode == .smpte:
      mode = .unknown
    case (.beats, .off) where mode == .beats:
      mode = .unknown
    default:
      break
    }
    if mode != previousMode {
      timecodeCells = Array(repeating: nil, count: Self.timecodeDigitCount)
    }
  }

  public var receivedTimecodeDigitCount: Int {
    timecodeCells.compactMap(\.self).count
  }

  public var formattedTimecode: String? {
    Self.render(cells: timecodeCells)
  }

  public var formattedAssignment: String? {
    Self.render(cells: assignmentCells)
  }

  public func matchesSMPTE(_ position: SMPTEPosition) -> Bool {
    guard mode == .smpte, receivedTimecodeDigitCount == Self.timecodeDigitCount else {
      return false
    }
    let digits = timecodeCells.compactMap { cell -> Character? in
      guard let character = cell?.character, character != " " else { return nil }
      return character
    }
    guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
      return false
    }
    let compact = String(digits)
    let hh = Self.twoDigit(position.hours)
    let mm = Self.twoDigit(position.minutes)
    let ss = Self.twoDigit(position.seconds)
    let ff = Self.twoDigit(position.frames)
    let eightDigit = "\(hh)\(mm)\(ss)\(ff)"
    let tenDigitPadded = "0\(hh)\(mm)\(ss)0\(ff)"
    return compact == eightDigit || compact == tenDigitPadded
  }

  private static func twoDigit(_ value: UInt8) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }

  private static func render(cells: [MCUSevenSegmentCell?]) -> String? {
    guard cells.contains(where: { $0 != nil }) else {
      return nil
    }
    var output = ""
    output.reserveCapacity(cells.count * 2)
    for cell in cells {
      guard let cell else {
        output.append("?")
        continue
      }
      output.append(cell.character)
      if cell.hasDot {
        output.append(".")
      }
    }
    return output
  }
}

public enum MCUHandshake {
  public static let manufacturerID: [UInt8] = [0x00, 0x00, 0x66]
  public static let serialLength = 7
  public static let challengeLength = 4
  public static let versionLength = 5

  public static let defaultSerial: [UInt8] = Array("FR00001".utf8)
  public static let defaultChallenge: [UInt8] = [0x12, 0x34, 0x56, 0x02]
  public static let defaultFirmwareVersion: [UInt8] = Array("V1.00".utf8)

  public static func computeChallengeResponse(_ challenge: [UInt8]) throws -> [UInt8] {
    guard challenge.count == challengeLength else {
      throw MCUProtocolError.invalidChallengeLength(
        expected: challengeLength,
        actual: challenge.count
      )
    }
    for byte in challenge {
      guard byte <= 0x7F else {
        throw MCUProtocolError.invalidSevenBitValue(byte)
      }
    }

    let c0 = Int(challenge[0])
    let c1 = Int(challenge[1])
    let c2 = Int(challenge[2])
    let c3 = Int(challenge[3])

    let r0 = (c0 + (c1 ^ 0x0A) - c3) & 0x7F
    let r1 = ((c2 >> 4) ^ (c0 + c3)) & 0x7F
    let r2 = ((c3 - (c2 << 2)) ^ (c0 | c1)) & 0x7F
    let r3 = (c1 - c2 + (0xF0 ^ (c3 << 4))) & 0x7F

    return [UInt8(r0), UInt8(r1), UInt8(r2), UInt8(r3)]
  }
}

public enum MCUMessage: Equatable, Sendable {
  case deviceQuery(model: MCUModelID)
  case hostConnectionQuery(model: MCUModelID, serial: [UInt8], challenge: [UInt8])
  case hostConnectionReply(model: MCUModelID, serial: [UInt8], response: [UInt8])
  case hostConnectionConfirmation(model: MCUModelID, serial: [UInt8])
  case hostConnectionError(model: MCUModelID, serial: [UInt8])
  case firmwareVersionRequest(model: MCUModelID)
  case firmwareVersionReply(model: MCUModelID, version: [UInt8])
  case transportLED(MCUTransportButton, MCULEDState)
  case modeLED(MCUModeLED, MCULEDState)
  case timecodeDigit(indexFromRight: Int, cell: MCUSevenSegmentCell)
  case assignmentDigit(indexFromRight: Int, cell: MCUSevenSegmentCell)
  case timecodeSysEx(model: MCUModelID, cells: [MCUSevenSegmentCell])
}

public enum MCUCodec {
  public static let timecodeCCBase: UInt8 = 0x40
  public static let assignmentCCBase: UInt8 = 0x4A

  public static func encodeButtonPress(_ button: MCUTransportButton) -> MIDIFrame {
    .noteOn(channel: 0, note: button.rawValue, velocity: 0x7F)
  }

  public static func encodeButtonRelease(_ button: MCUTransportButton) -> MIDIFrame {
    .noteOn(channel: 0, note: button.rawValue, velocity: 0x00)
  }

  public static func encodeButtonTap(_ button: MCUTransportButton) -> [MIDIFrame] {
    [encodeButtonPress(button), encodeButtonRelease(button)]
  }

  public static func encode(_ message: MCUMessage) throws -> MIDIFrame {
    switch message {
    case .deviceQuery(let model):
      return .sysEx(payload: MCUHandshake.manufacturerID + [model.rawValue, 0x00])

    case .hostConnectionQuery(let model, let serial, let challenge):
      try validateFixedBytes(serial, expected: MCUHandshake.serialLength, isSerial: true)
      try validateFixedBytes(challenge, expected: MCUHandshake.challengeLength, isChallenge: true)
      return .sysEx(
        payload: MCUHandshake.manufacturerID + [model.rawValue, 0x01] + serial + challenge
      )

    case .hostConnectionReply(let model, let serial, let response):
      try validateFixedBytes(serial, expected: MCUHandshake.serialLength, isSerial: true)
      try validateFixedBytes(response, expected: MCUHandshake.challengeLength, isChallenge: true)
      return .sysEx(
        payload: MCUHandshake.manufacturerID + [model.rawValue, 0x02] + serial + response
      )

    case .hostConnectionConfirmation(let model, let serial):
      try validateFixedBytes(serial, expected: MCUHandshake.serialLength, isSerial: true)
      return .sysEx(
        payload: MCUHandshake.manufacturerID + [model.rawValue, 0x03] + serial
      )

    case .hostConnectionError(let model, let serial):
      try validateFixedBytes(serial, expected: MCUHandshake.serialLength, isSerial: true)
      return .sysEx(
        payload: MCUHandshake.manufacturerID + [model.rawValue, 0x04] + serial
      )

    case .firmwareVersionRequest(let model):
      return .sysEx(payload: MCUHandshake.manufacturerID + [model.rawValue, 0x13, 0x00])

    case .firmwareVersionReply(let model, let version):
      try validateFixedBytes(version, expected: MCUHandshake.versionLength, isVersion: true)
      return .sysEx(
        payload: MCUHandshake.manufacturerID + [model.rawValue, 0x14] + version
      )

    case .transportLED(let button, let state):
      return .noteOn(channel: 0, note: button.rawValue, velocity: state.encodedVelocity)

    case .modeLED(let led, let state):
      return .noteOn(channel: 0, note: led.rawValue, velocity: state.encodedVelocity)

    case .timecodeDigit(let indexFromRight, let cell):
      guard (0..<MCUTimecodeDisplay.timecodeDigitCount).contains(indexFromRight) else {
        throw MCUProtocolError.invalidDisplayDigitIndex(indexFromRight)
      }
      return .controlChange(
        channel: 0,
        controller: timecodeCCBase + UInt8(indexFromRight),
        value: try cell.encodeByte()
      )

    case .assignmentDigit(let indexFromRight, let cell):
      guard (0..<MCUTimecodeDisplay.assignmentDigitCount).contains(indexFromRight) else {
        throw MCUProtocolError.invalidDisplayDigitIndex(indexFromRight)
      }
      return .controlChange(
        channel: 0,
        controller: assignmentCCBase + UInt8(indexFromRight),
        value: try cell.encodeByte()
      )

    case .timecodeSysEx(let model, let cells):
      let encoded = try cells.map { try $0.encodeByte() }
      return .sysEx(payload: MCUHandshake.manufacturerID + [model.rawValue, 0x10] + encoded)
    }
  }

  public static func decodeInbound(_ frame: MIDIFrame) -> MCUMessage? {
    switch frame {
    case .noteOn(let channel, let note, let velocity) where channel == 0:
      let state = MCULEDState.decode(velocity: velocity)
      if let button = MCUTransportButton(rawValue: note) {
        return .transportLED(button, state)
      }
      if let led = MCUModeLED(rawValue: note) {
        return .modeLED(led, state)
      }
      return nil

    case .noteOff(let channel, let note, _) where channel == 0:
      if let button = MCUTransportButton(rawValue: note) {
        return .transportLED(button, .off)
      }
      if let led = MCUModeLED(rawValue: note) {
        return .modeLED(led, .off)
      }
      return nil

    case .controlChange(let channel, let controller, let value) where channel == 0 || channel == 15:
      if controller >= timecodeCCBase,
        controller < timecodeCCBase + UInt8(MCUTimecodeDisplay.timecodeDigitCount)
      {
        return .timecodeDigit(
          indexFromRight: Int(controller - timecodeCCBase),
          cell: MCUSevenSegmentCell.decode(byte: value)
        )
      }
      if controller >= assignmentCCBase,
        controller < assignmentCCBase + UInt8(MCUTimecodeDisplay.assignmentDigitCount)
      {
        return .assignmentDigit(
          indexFromRight: Int(controller - assignmentCCBase),
          cell: MCUSevenSegmentCell.decode(byte: value)
        )
      }
      return nil

    case .sysEx(let payload):
      return decodeSysEx(payload)

    default:
      return nil
    }
  }

  private static func decodeSysEx(_ payload: [UInt8]) -> MCUMessage? {
    guard payload.count >= 5,
      Array(payload.prefix(3)) == MCUHandshake.manufacturerID,
      let model = MCUModelID(rawValue: payload[3])
    else {
      return nil
    }

    let command = payload[4]
    let body = Array(payload.dropFirst(5))

    switch command {
    case 0x00 where body.isEmpty:
      return .deviceQuery(model: model)
    case 0x01 where body.count == MCUHandshake.serialLength + MCUHandshake.challengeLength:
      let serial = Array(body.prefix(MCUHandshake.serialLength))
      let challenge = Array(body.dropFirst(MCUHandshake.serialLength))
      return .hostConnectionQuery(model: model, serial: serial, challenge: challenge)
    case 0x02 where body.count == MCUHandshake.serialLength + MCUHandshake.challengeLength:
      let serial = Array(body.prefix(MCUHandshake.serialLength))
      let response = Array(body.dropFirst(MCUHandshake.serialLength))
      return .hostConnectionReply(model: model, serial: serial, response: response)
    case 0x03 where body.count == MCUHandshake.serialLength:
      return .hostConnectionConfirmation(model: model, serial: body)
    case 0x04 where body.count == MCUHandshake.serialLength:
      return .hostConnectionError(model: model, serial: body)
    case 0x13 where body == [0x00]:
      return .firmwareVersionRequest(model: model)
    case 0x14 where body.count == MCUHandshake.versionLength:
      return .firmwareVersionReply(model: model, version: body)
    case 0x10 where !body.isEmpty && body.count <= MCUTimecodeDisplay.timecodeDigitCount:
      return .timecodeSysEx(
        model: model,
        cells: body.map { MCUSevenSegmentCell.decode(byte: $0) }
      )
    default:
      return nil
    }
  }

  private static func validateFixedBytes(
    _ bytes: [UInt8],
    expected: Int,
    isSerial: Bool = false,
    isChallenge: Bool = false,
    isVersion: Bool = false
  ) throws {
    if bytes.count != expected {
      if isSerial {
        throw MCUProtocolError.invalidSerialLength(expected: expected, actual: bytes.count)
      }
      if isChallenge {
        throw MCUProtocolError.invalidChallengeLength(expected: expected, actual: bytes.count)
      }
      if isVersion {
        throw MCUProtocolError.invalidVersionLength(expected: expected, actual: bytes.count)
      }
    }
    for byte in bytes {
      guard byte <= 0x7F else {
        throw MCUProtocolError.invalidSevenBitValue(byte)
      }
    }
  }
}
