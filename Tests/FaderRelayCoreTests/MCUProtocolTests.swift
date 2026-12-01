import FaderRelayCore
import Testing

@Suite("MCU Protocol Codec and Display State")
struct MCUProtocolTests {
  @Test("encodes transport button taps as Note On 0x7F followed by Note On 0x00")
  func transportButtonNoteNumbers() throws {
    let expected: [(MCUTransportButton, UInt8)] = [
      (.smpteBeatsToggle, 0x35),
      (.cycle, 0x56),
      (.drop, 0x57),
      (.replace, 0x58),
      (.click, 0x59),
      (.solo, 0x5A),
      (.rewind, 0x5B),
      (.fastForward, 0x5C),
      (.stop, 0x5D),
      (.play, 0x5E),
      (.record, 0x5F),
    ]

    for (button, note) in expected {
      let tap = MCUCodec.encodeButtonTap(button)
      #expect(tap.count == 2)
      #expect(try tap[0].encodeBytes() == [0x90, note, 0x7F])
      #expect(try tap[1].encodeBytes() == [0x90, note, 0x00])
    }
  }

  @Test("decodes transport and mode LEDs preserving off, flashing, and on states")
  func ledFeedbackDecoding() {
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x5E, velocity: 0x00))
        == .transportLED(.play, .off)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x5E, velocity: 0x01))
        == .transportLED(.play, .flashing)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x5E, velocity: 0x7F))
        == .transportLED(.play, .on)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOff(channel: 0, note: 0x5F, velocity: 0x00))
        == .transportLED(.record, .off)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x71, velocity: 0x7F))
        == .modeLED(.smpte, .on)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x72, velocity: 0x7F))
        == .modeLED(.beats, .on)
    )
    #expect(
      MCUCodec.decodeInbound(.noteOn(channel: 0, note: 0x73, velocity: 0x01))
        == .modeLED(.rudeSolo, .flashing)
    )
  }

  @Test("computes hardware-verified MCU handshake challenge response")
  func challengeResponseVector() throws {
    let response = try MCUHandshake.computeChallengeResponse([0x12, 0x34, 0x56, 0x02])
    #expect(response == [0x4E, 0x11, 0x1C, 0x2E])
  }

  @Test("encodes and decodes MCU and legacy Logic Control SysEx handshake frames byte-exact")
  func handshakeSysExFrames() throws {
    let mcuQuery = try MCUCodec.encode(.deviceQuery(model: .mackieControl))
    #expect(try mcuQuery.encodeBytes() == [0xF0, 0x00, 0x00, 0x66, 0x14, 0x00, 0xF7])
    #expect(MCUCodec.decodeInbound(mcuQuery) == .deviceQuery(model: .mackieControl))

    let lcQuery = try MCUCodec.encode(.deviceQuery(model: .logicControl))
    #expect(try lcQuery.encodeBytes() == [0xF0, 0x00, 0x00, 0x66, 0x10, 0x00, 0xF7])
    #expect(MCUCodec.decodeInbound(lcQuery) == .deviceQuery(model: .logicControl))

    let serial: [UInt8] = [0x46, 0x52, 0x30, 0x30, 0x30, 0x30, 0x31]
    let challenge: [UInt8] = [0x12, 0x34, 0x56, 0x02]
    let connQuery = try MCUCodec.encode(
      .hostConnectionQuery(model: .mackieControl, serial: serial, challenge: challenge)
    )
    #expect(
      try connQuery.encodeBytes() == [
        0xF0, 0x00, 0x00, 0x66, 0x14, 0x01,
        0x46, 0x52, 0x30, 0x30, 0x30, 0x30, 0x31,
        0x12, 0x34, 0x56, 0x02,
        0xF7,
      ]
    )
    #expect(
      MCUCodec.decodeInbound(connQuery)
        == .hostConnectionQuery(model: .mackieControl, serial: serial, challenge: challenge)
    )

    let response = try MCUHandshake.computeChallengeResponse(challenge)
    let connReply = try MCUCodec.encode(
      .hostConnectionReply(model: .mackieControl, serial: serial, response: response)
    )
    #expect(
      try connReply.encodeBytes() == [
        0xF0, 0x00, 0x00, 0x66, 0x14, 0x02,
        0x46, 0x52, 0x30, 0x30, 0x30, 0x30, 0x31,
        0x4E, 0x11, 0x1C, 0x2E,
        0xF7,
      ]
    )
    #expect(
      MCUCodec.decodeInbound(connReply)
        == .hostConnectionReply(model: .mackieControl, serial: serial, response: response)
    )

    let confirm = try MCUCodec.encode(
      .hostConnectionConfirmation(model: .mackieControl, serial: serial)
    )
    #expect(
      try confirm.encodeBytes() == [
        0xF0, 0x00, 0x00, 0x66, 0x14, 0x03,
        0x46, 0x52, 0x30, 0x30, 0x30, 0x30, 0x31,
        0xF7,
      ]
    )
    #expect(
      MCUCodec.decodeInbound(confirm)
        == .hostConnectionConfirmation(model: .mackieControl, serial: serial)
    )

    let fwRequest = try MCUCodec.encode(.firmwareVersionRequest(model: .mackieControl))
    #expect(try fwRequest.encodeBytes() == [0xF0, 0x00, 0x00, 0x66, 0x14, 0x13, 0x00, 0xF7])
    #expect(MCUCodec.decodeInbound(fwRequest) == .firmwareVersionRequest(model: .mackieControl))

    let version: [UInt8] = Array("V1.00".utf8)
    let fwReply = try MCUCodec.encode(
      .firmwareVersionReply(model: .mackieControl, version: version)
    )
    #expect(
      try fwReply.encodeBytes() == [
        0xF0, 0x00, 0x00, 0x66, 0x14, 0x14, 0x56, 0x31, 0x2E, 0x30, 0x30, 0xF7,
      ]
    )
    #expect(
      MCUCodec.decodeInbound(fwReply)
        == .firmwareVersionReply(model: .mackieControl, version: version)
    )
  }

  @Test("decodes 7-segment display cells including dot bit, letters, and right-to-left CC indexing")
  func sevenSegmentDisplayDecoding() throws {
    let dottedOne = MCUSevenSegmentCell.decode(byte: 0x71)
    #expect(dottedOne == MCUSevenSegmentCell(character: "1", hasDot: true))
    #expect(try dottedOne.encodeByte() == 0x71)

    let letterA = MCUSevenSegmentCell.decode(byte: 0x01)
    #expect(letterA == MCUSevenSegmentCell(character: "A", hasDot: false))
    #expect(try letterA.encodeByte() == 0x01)

    let space = MCUSevenSegmentCell.decode(byte: 0x20)
    #expect(space == MCUSevenSegmentCell(character: " ", hasDot: false))
    #expect(try space.encodeByte() == 0x20)

    var display = MCUTimecodeDisplay()
    #expect(display.formattedTimecode == nil)
    #expect(display.mode == .unknown)

    display.applyModeLED(.smpte, state: .on)
    #expect(display.mode == .smpte)

    let rightDigit = MCUCodec.decodeInbound(
      .controlChange(channel: 0, controller: 0x40, value: 0x34))
    let leftDigit = MCUCodec.decodeInbound(
      .controlChange(channel: 15, controller: 0x49, value: 0x30))
    let assignRight = MCUCodec.decodeInbound(
      .controlChange(channel: 0, controller: 0x4A, value: 0x32))
    let assignLeft = MCUCodec.decodeInbound(
      .controlChange(channel: 0, controller: 0x4B, value: 0x01))

    if case .timecodeDigit(let idx, let cell) = rightDigit {
      display.applyTimecodeDigit(indexFromRight: idx, cell: cell)
    } else {
      Issue.record("Expected timecodeDigit for CC 0x40")
    }

    if case .timecodeDigit(let idx, let cell) = leftDigit {
      display.applyTimecodeDigit(indexFromRight: idx, cell: cell)
    } else {
      Issue.record("Expected timecodeDigit for CC 0x49 on channel 15")
    }

    if case .assignmentDigit(let idx, let cell) = assignRight {
      display.applyAssignmentDigit(indexFromRight: idx, cell: cell)
    } else {
      Issue.record("Expected assignmentDigit for CC 0x4A")
    }

    if case .assignmentDigit(let idx, let cell) = assignLeft {
      display.applyAssignmentDigit(indexFromRight: idx, cell: cell)
    } else {
      Issue.record("Expected assignmentDigit for CC 0x4B")
    }

    #expect(display.receivedTimecodeDigitCount == 2)
    #expect(display.formattedTimecode == "0????????4")
    #expect(display.formattedAssignment == "A2")
  }

  @Test("decodes legacy Logic Control bulk timecode SysEx 0x10")
  func legacyTimecodeSysEx() throws {
    let bytes: [UInt8] = [
      0xF0, 0x00, 0x00, 0x66, 0x10, 0x10,
      0x34, 0x30, 0x73, 0x30, 0x72, 0x30, 0x71, 0x30, 0x20, 0x20,
      0xF7,
    ]
    let frame = try MIDIFrame.decodeBytes(bytes)
    guard case .timecodeSysEx(let model, let cells) = MCUCodec.decodeInbound(frame) else {
      Issue.record("Expected timecodeSysEx")
      return
    }
    #expect(model == .logicControl)
    var display = MCUTimecodeDisplay()
    display.applyTimecodeBulk(cells: cells)
    #expect(display.receivedTimecodeDigitCount == 10)
    #expect(display.formattedTimecode == "  01.02.03.04")
  }
}
