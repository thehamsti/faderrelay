import Foundation

public enum MIDICodecError: Error, Equatable, Sendable {
  case invalidGroup(UInt8)
  case invalidChannel(UInt8)
  case invalidDataByte(UInt8)
  case invalidStatusByte(UInt8)
  case invalidPacketLength(expected: Int, actual: Int)
  case malformedSysEx
}

public enum MIDIFrame: Equatable, Sendable {
  case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
  case noteOff(channel: UInt8, note: UInt8, velocity: UInt8)
  case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
  case sysEx(payload: [UInt8])

  public func encodeBytes() throws -> [UInt8] {
    switch self {
    case .noteOn(let channel, let note, let velocity):
      try Self.validateChannel(channel)
      try Self.validateDataByte(note)
      try Self.validateDataByte(velocity)
      return [0x90 | channel, note, velocity]
    case .noteOff(let channel, let note, let velocity):
      try Self.validateChannel(channel)
      try Self.validateDataByte(note)
      try Self.validateDataByte(velocity)
      return [0x80 | channel, note, velocity]
    case .controlChange(let channel, let controller, let value):
      try Self.validateChannel(channel)
      try Self.validateDataByte(controller)
      try Self.validateDataByte(value)
      return [0xB0 | channel, controller, value]
    case .sysEx(let payload):
      for byte in payload {
        try Self.validateDataByte(byte)
      }
      var result: [UInt8] = []
      result.reserveCapacity(payload.count + 2)
      result.append(0xF0)
      result.append(contentsOf: payload)
      result.append(0xF7)
      return result
    }
  }

  public static func decodeBytes(_ bytes: [UInt8]) throws -> MIDIFrame {
    guard let status = bytes.first else {
      throw MIDICodecError.invalidPacketLength(expected: 1, actual: 0)
    }

    if status == 0xF0 {
      guard bytes.count >= 2, bytes.last == 0xF7 else {
        throw MIDICodecError.malformedSysEx
      }
      let payload = Array(bytes.dropFirst().dropLast())
      for byte in payload {
        guard byte <= 0x7F else {
          throw MIDICodecError.malformedSysEx
        }
      }
      return .sysEx(payload: payload)
    }

    let messageType = status & 0xF0
    let channel = status & 0x0F

    switch messageType {
    case 0x80, 0x90, 0xB0:
      guard bytes.count == 3 else {
        throw MIDICodecError.invalidPacketLength(expected: 3, actual: bytes.count)
      }
      let data1 = bytes[1]
      let data2 = bytes[2]
      try validateDataByte(data1)
      try validateDataByte(data2)
      switch messageType {
      case 0x80:
        return .noteOff(channel: channel, note: data1, velocity: data2)
      case 0x90:
        return .noteOn(channel: channel, note: data1, velocity: data2)
      default:
        return .controlChange(channel: channel, controller: data1, value: data2)
      }
    default:
      throw MIDICodecError.invalidStatusByte(status)
    }
  }

  private static func validateChannel(_ channel: UInt8) throws {
    guard channel <= 0x0F else {
      throw MIDICodecError.invalidChannel(channel)
    }
  }

  private static func validateDataByte(_ byte: UInt8) throws {
    guard byte <= 0x7F else {
      throw MIDICodecError.invalidDataByte(byte)
    }
  }
}

public enum UMPCodec {
  public static let midi1ChannelVoiceType: UInt8 = 0x2
  public static let data64SysEx7Type: UInt8 = 0x3

  public enum SysEx7Status: UInt8, Sendable {
    case complete = 0x0
    case start = 0x1
    case `continue` = 0x2
    case end = 0x3
  }

  public static func encode(_ frame: MIDIFrame, group: UInt8 = 0) throws -> [UInt32] {
    guard group <= 0x0F else {
      throw MIDICodecError.invalidGroup(group)
    }
    let groupBits = UInt32(group)
    switch frame {
    case .noteOn, .noteOff, .controlChange:
      let bytes = try frame.encodeBytes()
      let word =
        (UInt32(midi1ChannelVoiceType) << 28)
        | (groupBits << 24)
        | (UInt32(bytes[0]) << 16)
        | (UInt32(bytes[1]) << 8)
        | UInt32(bytes[2])
      return [word]

    case .sysEx(let payload):
      for byte in payload {
        guard byte <= 0x7F else {
          throw MIDICodecError.invalidDataByte(byte)
        }
      }
      if payload.count <= 6 {
        return packSysEx7Packet(
          group: groupBits,
          status: .complete,
          chunk: payload[...]
        )
      }
      var words: [UInt32] = []
      let totalChunks = (payload.count + 5) / 6
      words.reserveCapacity(totalChunks * 2)
      var offset = 0
      var chunkIndex = 0
      while offset < payload.count {
        let end = min(offset + 6, payload.count)
        let status: SysEx7Status
        if chunkIndex == 0 {
          status = .start
        } else if end == payload.count {
          status = .end
        } else {
          status = .continue
        }
        words.append(
          contentsOf: packSysEx7Packet(
            group: groupBits,
            status: status,
            chunk: payload[offset..<end]
          )
        )
        offset = end
        chunkIndex += 1
      }
      return words
    }
  }

  public static func wordCount(forMessageType messageType: UInt8) -> Int {
    switch messageType {
    case 0x0, 0x1, 0x2, 0x6, 0x7:
      return 1
    case 0x3, 0x4, 0x8, 0x9, 0xA:
      return 2
    case 0xB, 0xC:
      return 3
    case 0x5, 0xD, 0xE, 0xF:
      return 4
    default:
      return 1
    }
  }

  private static func packSysEx7Packet(
    group: UInt32,
    status: SysEx7Status,
    chunk: ArraySlice<UInt8>
  ) -> [UInt32] {
    let count = UInt32(chunk.count)
    let bytes = Array(chunk)
    let b0 = bytes.count > 0 ? UInt32(bytes[0]) : 0
    let b1 = bytes.count > 1 ? UInt32(bytes[1]) : 0
    let b2 = bytes.count > 2 ? UInt32(bytes[2]) : 0
    let b3 = bytes.count > 3 ? UInt32(bytes[3]) : 0
    let b4 = bytes.count > 4 ? UInt32(bytes[4]) : 0
    let b5 = bytes.count > 5 ? UInt32(bytes[5]) : 0

    let word0 =
      (UInt32(data64SysEx7Type) << 28)
      | (group << 24)
      | (UInt32(status.rawValue) << 20)
      | (count << 16)
      | (b0 << 8)
      | b1
    let word1 =
      (b2 << 24)
      | (b3 << 16)
      | (b4 << 8)
      | b5
    return [word0, word1]
  }
}

public struct UMPDecoder: Sendable {
  public static let defaultMaxSysExBytes = 4096

  private let maxSysExBytes: Int
  private var pendingSysExByGroup: [UInt8: [UInt8]] = [:]

  public init(maxSysExBytes: Int = defaultMaxSysExBytes) {
    self.maxSysExBytes = max(6, maxSysExBytes)
  }

  public mutating func reset() {
    pendingSysExByGroup.removeAll()
  }

  public mutating func decode(words: [UInt32]) -> [MIDIFrame] {
    var frames: [MIDIFrame] = []
    var index = 0

    while index < words.count {
      let word0 = words[index]
      let messageType = UInt8((word0 >> 28) & 0x0F)
      let packetWords = UMPCodec.wordCount(forMessageType: messageType)
      guard index + packetWords <= words.count else {
        break
      }

      switch messageType {
      case UMPCodec.midi1ChannelVoiceType:
        let status = UInt8((word0 >> 16) & 0xFF)
        let data1 = UInt8((word0 >> 8) & 0xFF)
        let data2 = UInt8(word0 & 0xFF)
        if let frame = try? MIDIFrame.decodeBytes([status, data1, data2]) {
          frames.append(frame)
        }

      case UMPCodec.data64SysEx7Type:
        let word1 = words[index + 1]
        let group = UInt8((word0 >> 24) & 0x0F)
        let statusRaw = UInt8((word0 >> 20) & 0x0F)
        let byteCount = Int((word0 >> 16) & 0x0F)
        guard byteCount <= 6, let status = UMPCodec.SysEx7Status(rawValue: statusRaw) else {
          pendingSysExByGroup.removeValue(forKey: group)
          index += packetWords
          continue
        }
        let extracted = extractSysEx7Bytes(word0: word0, word1: word1, count: byteCount)
        guard extracted.allSatisfy({ $0 <= 0x7F }) else {
          pendingSysExByGroup.removeValue(forKey: group)
          index += packetWords
          continue
        }

        switch status {
        case .complete:
          pendingSysExByGroup.removeValue(forKey: group)
          if extracted.count <= maxSysExBytes {
            frames.append(.sysEx(payload: extracted))
          }
        case .start:
          if extracted.count <= maxSysExBytes {
            pendingSysExByGroup[group] = extracted
          } else {
            pendingSysExByGroup.removeValue(forKey: group)
          }
        case .continue:
          if var payload = pendingSysExByGroup[group] {
            if payload.count + extracted.count <= maxSysExBytes {
              payload.append(contentsOf: extracted)
              pendingSysExByGroup[group] = payload
            } else {
              pendingSysExByGroup.removeValue(forKey: group)
            }
          }
        case .end:
          if var payload = pendingSysExByGroup.removeValue(forKey: group) {
            if payload.count + extracted.count <= maxSysExBytes {
              payload.append(contentsOf: extracted)
              frames.append(.sysEx(payload: payload))
            }
          }
        }

      default:
        break
      }

      index += packetWords
    }

    return frames
  }

  private func extractSysEx7Bytes(word0: UInt32, word1: UInt32, count: Int) -> [UInt8] {
    let all: [UInt8] = [
      UInt8((word0 >> 8) & 0xFF),
      UInt8(word0 & 0xFF),
      UInt8((word1 >> 24) & 0xFF),
      UInt8((word1 >> 16) & 0xFF),
      UInt8((word1 >> 8) & 0xFF),
      UInt8(word1 & 0xFF),
    ]
    return Array(all.prefix(count))
  }
}
