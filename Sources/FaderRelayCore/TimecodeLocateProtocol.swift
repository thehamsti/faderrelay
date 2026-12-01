import Foundation

public enum TimecodeError: Error, Equatable, Sendable {
  case invalidFormat(String)
  case invalidHours(UInt8)
  case invalidMinutes(UInt8)
  case invalidSeconds(UInt8)
  case invalidFrames(UInt8, maxExclusive: UInt8)
  case invalidSubframes(UInt8)
  case invalidDropFramePosition(hours: UInt8, minutes: UInt8, seconds: UInt8, frames: UInt8)
  case invalidDeviceID(UInt8)
}

public enum SMPTEFrameRate: String, CaseIterable, Equatable, Sendable, Codable {
  case fps24 = "24"
  case fps25 = "25"
  case fps2997Drop = "29.97df"
  case fps30 = "30"

  public var rateCode: UInt8 {
    switch self {
    case .fps24:
      return 0
    case .fps25:
      return 1
    case .fps2997Drop:
      return 2
    case .fps30:
      return 3
    }
  }

  public var maxFrameCount: UInt8 {
    switch self {
    case .fps24:
      return 24
    case .fps25:
      return 25
    case .fps2997Drop, .fps30:
      return 30
    }
  }

  public static func fromRateCode(_ code: UInt8) -> SMPTEFrameRate? {
    switch code {
    case 0:
      return .fps24
    case 1:
      return .fps25
    case 2:
      return .fps2997Drop
    case 3:
      return .fps30
    default:
      return nil
    }
  }
}

public struct SMPTEPosition: Equatable, Sendable, Codable {
  public let hours: UInt8
  public let minutes: UInt8
  public let seconds: UInt8
  public let frames: UInt8
  public let subframes: UInt8
  public let frameRate: SMPTEFrameRate

  public init(
    hours: UInt8,
    minutes: UInt8,
    seconds: UInt8,
    frames: UInt8,
    subframes: UInt8 = 0,
    frameRate: SMPTEFrameRate
  ) throws {
    guard hours <= 23 else {
      throw TimecodeError.invalidHours(hours)
    }
    guard minutes <= 59 else {
      throw TimecodeError.invalidMinutes(minutes)
    }
    guard seconds <= 59 else {
      throw TimecodeError.invalidSeconds(seconds)
    }
    guard frames < frameRate.maxFrameCount else {
      throw TimecodeError.invalidFrames(frames, maxExclusive: frameRate.maxFrameCount)
    }
    guard subframes <= 99 else {
      throw TimecodeError.invalidSubframes(subframes)
    }
    if frameRate == .fps2997Drop, seconds == 0, minutes % 10 != 0, frames < 2 {
      throw TimecodeError.invalidDropFramePosition(
        hours: hours,
        minutes: minutes,
        seconds: seconds,
        frames: frames
      )
    }
    self.hours = hours
    self.minutes = minutes
    self.seconds = seconds
    self.frames = frames
    self.subframes = subframes
    self.frameRate = frameRate
  }

  public static func parse(_ text: String, frameRate: SMPTEFrameRate) throws -> SMPTEPosition {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let dotParts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
    guard dotParts.count == 1 || dotParts.count == 2 else {
      throw TimecodeError.invalidFormat(text)
    }

    let subframes: UInt8
    if dotParts.count == 2 {
      let subframePart = dotParts[1]
      guard !subframePart.isEmpty,
        subframePart.count <= 2,
        subframePart.allSatisfy(Self.isASCIIDigit),
        let parsed = UInt8(subframePart)
      else {
        throw TimecodeError.invalidFormat(text)
      }
      subframes = parsed
    } else {
      subframes = 0
    }

    let basePart = dotParts[0]
    let semicolonParts = basePart.split(separator: ";", omittingEmptySubsequences: false)
    let timeComponents: [Substring]
    switch semicolonParts.count {
    case 1:
      timeComponents = basePart.split(separator: ":", omittingEmptySubsequences: false)
    case 2:
      guard frameRate == .fps2997Drop else {
        throw TimecodeError.invalidFormat(text)
      }
      let hms = semicolonParts[0].split(separator: ":", omittingEmptySubsequences: false)
      guard hms.count == 3 else {
        throw TimecodeError.invalidFormat(text)
      }
      timeComponents = hms + [semicolonParts[1]]
    default:
      throw TimecodeError.invalidFormat(text)
    }

    guard timeComponents.count == 4,
      timeComponents.allSatisfy({ $0.count == 2 && $0.allSatisfy(Self.isASCIIDigit) }),
      let hours = UInt8(timeComponents[0]),
      let minutes = UInt8(timeComponents[1]),
      let seconds = UInt8(timeComponents[2]),
      let frames = UInt8(timeComponents[3])
    else {
      throw TimecodeError.invalidFormat(text)
    }

    return try SMPTEPosition(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      frames: frames,
      subframes: subframes,
      frameRate: frameRate
    )
  }

  private static func isASCIIDigit(_ character: Character) -> Bool {
    guard let ascii = character.asciiValue else { return false }
    return ascii >= 0x30 && ascii <= 0x39
  }

  public var packedHoursByte: UInt8 {
    (frameRate.rateCode << 5) | (hours & 0x1F)
  }

  public var formattedString: String {
    let separator = frameRate == .fps2997Drop ? ";" : ":"
    let base =
      "\(Self.twoDigit(hours)):\(Self.twoDigit(minutes)):\(Self.twoDigit(seconds))\(separator)\(Self.twoDigit(frames))"
    if subframes == 0 {
      return base
    }
    return "\(base).\(Self.twoDigit(subframes))"
  }

  private static func twoDigit(_ value: UInt8) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }
}

public enum LocateProtocol: String, CaseIterable, Equatable, Sendable, Codable {
  case mtc
  case mmc
}

public enum TimecodeLocateCodec {
  public static let allCallDeviceID: UInt8 = 0x7F

  public static func encodeMTCFullFrame(
    _ position: SMPTEPosition,
    deviceID: UInt8 = allCallDeviceID
  ) throws -> MIDIFrame {
    guard deviceID <= 0x7F else {
      throw TimecodeError.invalidDeviceID(deviceID)
    }
    return .sysEx(payload: [
      0x7F,
      deviceID,
      0x01,
      0x01,
      position.packedHoursByte,
      position.minutes,
      position.seconds,
      position.frames,
    ])
  }

  public static func decodeMTCFullFrame(_ frame: MIDIFrame) throws -> (
    deviceID: UInt8, position: SMPTEPosition
  )? {
    guard case .sysEx(let payload) = frame,
      payload.count == 8,
      payload[0] == 0x7F,
      payload[2] == 0x01,
      payload[3] == 0x01
    else {
      return nil
    }
    let deviceID = payload[1]
    let rateCode = (payload[4] >> 5) & 0x03
    let hours = payload[4] & 0x1F
    guard let frameRate = SMPTEFrameRate.fromRateCode(rateCode) else {
      return nil
    }
    let position = try SMPTEPosition(
      hours: hours,
      minutes: payload[5],
      seconds: payload[6],
      frames: payload[7],
      subframes: 0,
      frameRate: frameRate
    )
    return (deviceID: deviceID, position: position)
  }

  public static func encodeMMCLocate(
    _ position: SMPTEPosition,
    deviceID: UInt8 = allCallDeviceID
  ) throws -> MIDIFrame {
    guard deviceID <= 0x7F else {
      throw TimecodeError.invalidDeviceID(deviceID)
    }
    return .sysEx(payload: [
      0x7F,
      deviceID,
      0x06,
      0x44,
      0x06,
      0x01,
      position.packedHoursByte,
      position.minutes,
      position.seconds,
      position.frames,
      position.subframes,
    ])
  }

  public static func decodeMMCLocate(_ frame: MIDIFrame) throws -> (
    deviceID: UInt8, position: SMPTEPosition
  )? {
    guard case .sysEx(let payload) = frame,
      payload.count == 11,
      payload[0] == 0x7F,
      payload[2] == 0x06,
      payload[3] == 0x44,
      payload[4] == 0x06,
      payload[5] == 0x01
    else {
      return nil
    }
    let deviceID = payload[1]
    let rateCode = (payload[6] >> 5) & 0x03
    let hours = payload[6] & 0x1F
    guard let frameRate = SMPTEFrameRate.fromRateCode(rateCode) else {
      return nil
    }
    let position = try SMPTEPosition(
      hours: hours,
      minutes: payload[7],
      seconds: payload[8],
      frames: payload[9],
      subframes: payload[10],
      frameRate: frameRate
    )
    return (deviceID: deviceID, position: position)
  }

  public static func encodeLocate(
    _ position: SMPTEPosition,
    protocol locateProtocol: LocateProtocol,
    deviceID: UInt8 = allCallDeviceID
  ) throws -> MIDIFrame {
    switch locateProtocol {
    case .mtc:
      return try encodeMTCFullFrame(position, deviceID: deviceID)
    case .mmc:
      return try encodeMMCLocate(position, deviceID: deviceID)
    }
  }
}
