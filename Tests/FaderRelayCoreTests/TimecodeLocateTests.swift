import FaderRelayCore
import Testing

@Suite("SMPTE MTC Full Frame and MMC Locate Codecs")
struct TimecodeLocateTests {
  @Test("encodes and decodes MTC Full Frame byte-exact across frame rates")
  func mtcFullFrameByteExact() throws {
    let pos25 = try SMPTEPosition.parse("01:02:03:04", frameRate: .fps25)
    let mtc25 = try TimecodeLocateCodec.encodeMTCFullFrame(pos25)
    #expect(
      try mtc25.encodeBytes() == [
        0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x21, 0x02, 0x03, 0x04, 0xF7,
      ]
    )
    let decoded25 = try TimecodeLocateCodec.decodeMTCFullFrame(mtc25)
    #expect(decoded25?.deviceID == 0x7F)
    #expect(decoded25?.position == pos25)

    let pos24 = try SMPTEPosition.parse("01:00:00:23", frameRate: .fps24)
    let mtc24 = try TimecodeLocateCodec.encodeMTCFullFrame(pos24)
    #expect(
      try mtc24.encodeBytes() == [
        0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x01, 0x00, 0x00, 0x17, 0xF7,
      ]
    )

    let pos2997 = try SMPTEPosition.parse("01:01:00;02", frameRate: .fps2997Drop)
    let mtc2997 = try TimecodeLocateCodec.encodeMTCFullFrame(pos2997)
    #expect(
      try mtc2997.encodeBytes() == [
        0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x41, 0x01, 0x00, 0x02, 0xF7,
      ]
    )

    let pos30 = try SMPTEPosition.parse("02:15:30:29", frameRate: .fps30)
    let mtc30 = try TimecodeLocateCodec.encodeMTCFullFrame(pos30)
    #expect(
      try mtc30.encodeBytes() == [
        0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x62, 0x0F, 0x1E, 0x1D, 0xF7,
      ]
    )
  }

  @Test("encodes and decodes MMC Locate Target byte-exact including subframes")
  func mmcLocateByteExact() throws {
    let position = try SMPTEPosition.parse("01:02:03:04.50", frameRate: .fps25)
    let frame = try TimecodeLocateCodec.encodeMMCLocate(position)
    #expect(
      try frame.encodeBytes() == [
        0xF0, 0x7F, 0x7F, 0x06, 0x44, 0x06, 0x01, 0x21, 0x02, 0x03, 0x04, 0x32, 0xF7,
      ]
    )

    let decoded = try TimecodeLocateCodec.decodeMMCLocate(frame)
    #expect(decoded?.deviceID == 0x7F)
    #expect(decoded?.position == position)
  }

  @Test("validates SMPTE grammar, bounds, and 29.97 drop-frame skipped frame labels")
  func smpteValidation() throws {
    #expect(
      throws: TimecodeError.invalidDropFramePosition(hours: 1, minutes: 1, seconds: 0, frames: 0)
    ) {
      _ = try SMPTEPosition.parse("01:01:00;00", frameRate: .fps2997Drop)
    }
    #expect(
      throws: TimecodeError.invalidDropFramePosition(hours: 1, minutes: 1, seconds: 0, frames: 1)
    ) {
      _ = try SMPTEPosition.parse("01:01:00;01", frameRate: .fps2997Drop)
    }
    let tenthMinute = try SMPTEPosition.parse("01:10:00;00", frameRate: .fps2997Drop)
    #expect(tenthMinute.formattedString == "01:10:00;00")

    #expect(throws: TimecodeError.invalidFormat("01:02:03;04")) {
      _ = try SMPTEPosition.parse("01:02:03;04", frameRate: .fps25)
    }
    #expect(throws: TimecodeError.invalidFormat("01::02:03")) {
      _ = try SMPTEPosition.parse("01::02:03", frameRate: .fps25)
    }
    #expect(throws: TimecodeError.invalidFormat("01;02;03;04")) {
      _ = try SMPTEPosition.parse("01;02;03;04", frameRate: .fps2997Drop)
    }
    #expect(throws: TimecodeError.invalidFormat("1:02:03:04")) {
      _ = try SMPTEPosition.parse("1:02:03:04", frameRate: .fps25)
    }
    #expect(throws: TimecodeError.invalidFormat("01:00:00:00.100")) {
      _ = try SMPTEPosition.parse("01:00:00:00.100", frameRate: .fps30)
    }

    #expect(throws: TimecodeError.invalidFrames(24, maxExclusive: 24)) {
      _ = try SMPTEPosition.parse("01:00:00:24", frameRate: .fps24)
    }
    #expect(throws: TimecodeError.invalidHours(24)) {
      _ = try SMPTEPosition.parse("24:00:00:00", frameRate: .fps30)
    }
    #expect(throws: TimecodeError.invalidSubframes(100)) {
      _ = try SMPTEPosition(
        hours: 1,
        minutes: 0,
        seconds: 0,
        frames: 0,
        subframes: 100,
        frameRate: .fps30
      )
    }
  }
}
