import FaderRelayCore
import Testing

@Suite("MIDI 1.0 and UMP Codecs")
struct MIDIUMPCodecTests {
  @Test("encodes and decodes MIDI 1.0 note and control change frames byte-exact")
  func midi1ChannelVoiceRoundTrip() throws {
    let playPress = MIDIFrame.noteOn(channel: 0, note: 0x5E, velocity: 0x7F)
    #expect(try playPress.encodeBytes() == [0x90, 0x5E, 0x7F])
    #expect(try MIDIFrame.decodeBytes([0x90, 0x5E, 0x7F]) == playPress)

    let noteOff = MIDIFrame.noteOff(channel: 0, note: 0x5E, velocity: 0x00)
    #expect(try noteOff.encodeBytes() == [0x80, 0x5E, 0x00])
    #expect(try MIDIFrame.decodeBytes([0x80, 0x5E, 0x00]) == noteOff)

    let displayCC = MIDIFrame.controlChange(channel: 0, controller: 0x40, value: 0x71)
    #expect(try displayCC.encodeBytes() == [0xB0, 0x40, 0x71])
    #expect(try MIDIFrame.decodeBytes([0xB0, 0x40, 0x71]) == displayCC)

    let channel16CC = MIDIFrame.controlChange(channel: 15, controller: 0x49, value: 0x31)
    #expect(try channel16CC.encodeBytes() == [0xBF, 0x49, 0x31])
    #expect(try MIDIFrame.decodeBytes([0xBF, 0x49, 0x31]) == channel16CC)
  }

  @Test("rejects invalid MIDI channels, UMP groups, data bytes, and malformed SysEx")
  func midi1ValidationErrors() {
    #expect(throws: MIDICodecError.invalidGroup(16)) {
      _ = try UMPCodec.encode(.noteOn(channel: 0, note: 0x5E, velocity: 0x7F), group: 16)
    }
    #expect(throws: MIDICodecError.invalidChannel(16)) {
      _ = try MIDIFrame.noteOn(channel: 16, note: 0x5E, velocity: 0x7F).encodeBytes()
    }
    #expect(throws: MIDICodecError.invalidDataByte(0x80)) {
      _ = try MIDIFrame.noteOn(channel: 0, note: 0x80, velocity: 0x7F).encodeBytes()
    }
    #expect(throws: MIDICodecError.invalidDataByte(0xF7)) {
      _ = try MIDIFrame.sysEx(payload: [0x00, 0xF7]).encodeBytes()
    }
    #expect(throws: MIDICodecError.malformedSysEx) {
      _ = try MIDIFrame.decodeBytes([0xF0, 0x00, 0x00, 0x66])
    }
    #expect(throws: MIDICodecError.invalidPacketLength(expected: 3, actual: 2)) {
      _ = try MIDIFrame.decodeBytes([0x90, 0x5E])
    }
  }

  @Test("encodes and decodes UMP MIDI 1.0 channel voice packets")
  func umpChannelVoiceRoundTrip() throws {
    let frame = MIDIFrame.noteOn(channel: 0, note: 0x5E, velocity: 0x7F)
    let words = try UMPCodec.encode(frame)
    #expect(words == [0x2090_5E7F])

    var decoder = UMPDecoder()
    #expect(decoder.decode(words: words) == [frame])
  }

  @Test(
    "encodes and decodes UMP SysEx7 across complete, 6-byte boundary, and multi-packet payloads")
  func umpSysEx7ChunkingRoundTrip() throws {
    let payloads: [[UInt8]] = [
      [],
      [0x7F],
      [0x00, 0x00, 0x66, 0x14, 0x00],
      [0x00, 0x00, 0x66, 0x14, 0x13, 0x00],
      [0x00, 0x00, 0x66, 0x14, 0x01, 0x46, 0x52],
      [0x7F, 0x7F, 0x06, 0x44, 0x06, 0x01, 0x21, 0x02, 0x03, 0x04, 0x00],
      Array(repeating: 0x2A, count: 64),
    ]

    for payload in payloads {
      let frame = MIDIFrame.sysEx(payload: payload)
      let words = try UMPCodec.encode(frame)
      #expect(words.count % 2 == 0)
      if payload.count <= 6 {
        #expect(words.count == 2)
      } else {
        #expect(words.count == ((payload.count + 5) / 6) * 2)
      }

      var decoder = UMPDecoder()
      let decoded = decoder.decode(words: words)
      #expect(decoded == [frame])
    }
  }

  @Test(
    "reassembles SysEx7 split across callbacks, isolates UMP groups, and caps oversized payloads")
  func umpSysEx7StreamingGroupsAndSizeLimit() throws {
    let group0Payload: [UInt8] = [
      0x00, 0x00, 0x66, 0x14, 0x01,
      0x46, 0x52, 0x30, 0x30, 0x30, 0x30, 0x31,
      0x12, 0x34, 0x56, 0x02,
    ]
    let group1Complete: [UInt8] = [0x00, 0x00, 0x66, 0x14, 0x00]

    let group0Words = try UMPCodec.encode(.sysEx(payload: group0Payload), group: 0)
    let group1Words = try UMPCodec.encode(.sysEx(payload: group1Complete), group: 1)
    #expect(group0Words.count == 6)

    var decoder = UMPDecoder()
    #expect(decoder.decode(words: Array(group0Words[0..<2])).isEmpty)
    #expect(decoder.decode(words: group1Words) == [.sysEx(payload: group1Complete)])
    #expect(decoder.decode(words: Array(group0Words[2..<4])).isEmpty)
    #expect(decoder.decode(words: Array(group0Words[4..<6])) == [.sysEx(payload: group0Payload)])

    let orphanContinue: [UInt32] = [0x3026_0102, 0x0304_0506]
    let orphanEnd: [UInt32] = [0x3032_0708, 0x0000_0000]
    #expect(decoder.decode(words: orphanContinue).isEmpty)
    #expect(decoder.decode(words: orphanEnd).isEmpty)

    var boundedDecoder = UMPDecoder(maxSysExBytes: 12)
    let oversized = try UMPCodec.encode(.sysEx(payload: Array(repeating: 0x11, count: 18)))
    #expect(boundedDecoder.decode(words: oversized).isEmpty)
  }
}
