import FaderRelayCore
import FaderRelayMac
import Foundation
import Testing

#if os(macOS)
  import CoreMIDI
  import Darwin
  import os

  @Suite("FaderRelayMac CoreMIDI Loopback", .serialized)
  struct CoreMIDILoopbackTests {
    @Test("delivers outbound MCU taps, large >64-word SysEx, and sync frames over UMP loopback")
    func outboundUMPAndLargeSysExLoopback() async throws {
      let suffix = UUID().uuidString.prefix(8)
      let config = CoreMIDIPortConfiguration(
        clientName: "FaderRelayTest-\(suffix)",
        endpoints: TransportEndpointNames(
          mcuSource: "FaderRelay MCU Test \(suffix)",
          mcuDestination: "FaderRelay MCU Test \(suffix)",
          syncSource: "FaderRelay Sync Test \(suffix)"
        ),
        isPrivate: true
      )
      let port = try CoreMIDITransportPort(configuration: config)

      var peerClient: MIDIClientRef = 0
      #expect(
        MIDIClientCreate("LoopbackPeer-\(suffix)" as CFString, nil, nil, &peerClient) == noErr)
      defer { MIDIClientDispose(peerClient) }

      let mcuCollector = FrameCollector()
      let syncCollector = FrameCollector()

      var mcuInputPort: MIDIPortRef = 0
      #expect(
        MIDIInputPortCreateWithProtocol(
          peerClient,
          "PeerMCUIn-\(suffix)" as CFString,
          ._1_0,
          &mcuInputPort
        ) { eventList, _ in
          mcuCollector.append(words: CoreMIDIEventListBridge.extractWords(from: eventList))
        } == noErr
      )
      defer { MIDIPortDispose(mcuInputPort) }
      #expect(MIDIPortConnectSource(mcuInputPort, port.mcuSourceEndpoint, nil) == noErr)

      var syncInputPort: MIDIPortRef = 0
      #expect(
        MIDIInputPortCreateWithProtocol(
          peerClient,
          "PeerSyncIn-\(suffix)" as CFString,
          ._1_0,
          &syncInputPort
        ) { eventList, _ in
          syncCollector.append(words: CoreMIDIEventListBridge.extractWords(from: eventList))
        } == noErr
      )
      defer { MIDIPortDispose(syncInputPort) }
      #expect(MIDIPortConnectSource(syncInputPort, port.syncSourceEndpoint, nil) == noErr)

      let playTap = MCUCodec.encodeButtonTap(.play)
      let connQuery = try MCUCodec.encode(
        .hostConnectionQuery(
          model: .mackieControl,
          serial: MCUHandshake.defaultSerial,
          challenge: MCUHandshake.defaultChallenge
        )
      )
      let largePayload: [UInt8] = (0..<210).map { UInt8($0 % 0x7F) }
      let largeSysEx = MIDIFrame.sysEx(payload: largePayload)
      try await port.sendMCU(playTap + [connQuery, largeSysEx])

      let target = try SMPTEPosition.parse("01:02:03:04.25", frameRate: .fps25)
      let mtcFrame = try TimecodeLocateCodec.encodeMTCFullFrame(target)
      let mmcFrame = try TimecodeLocateCodec.encodeMMCLocate(target)
      try await port.sendSync([mtcFrame, mmcFrame])

      let receivedMCU = await mcuCollector.waitForCount(4, timeout: .seconds(2))
      #expect(receivedMCU == playTap + [connQuery, largeSysEx])

      let receivedSync = await syncCollector.waitForCount(2, timeout: .seconds(2))
      #expect(receivedSync == [mtcFrame, mmcFrame])

      await port.close()
    }

    @Test("delivers byte-exact MIDI 1.0 channel and SysEx bytes to a legacy MIDIPacketList peer")
    func outboundCrossProtocolLegacyPeerLoopback() async throws {
      let suffix = UUID().uuidString.prefix(8)
      let config = CoreMIDIPortConfiguration(
        clientName: "FaderRelayLegacy-\(suffix)",
        endpoints: TransportEndpointNames(
          mcuSource: "FaderRelay MCU Legacy \(suffix)",
          mcuDestination: "FaderRelay MCU Legacy \(suffix)",
          syncSource: "FaderRelay Sync Legacy \(suffix)"
        ),
        isPrivate: true
      )
      let port = try CoreMIDITransportPort(configuration: config)

      var peerClient: MIDIClientRef = 0
      #expect(
        MIDIClientCreate("LegacyPeer-\(suffix)" as CFString, nil, nil, &peerClient) == noErr
      )
      defer { MIDIClientDispose(peerClient) }

      let byteCollector = LegacyByteCollector()
      var legacyInputPort: MIDIPortRef = 0
      #expect(
        MIDIInputPortCreateWithBlock(
          peerClient,
          "LegacyIn-\(suffix)" as CFString,
          &legacyInputPort
        ) { packetList, _ in
          var bytes: [UInt8] = []
          for packet in packetList.unsafeSequence() {
            let length = Int(packet.pointee.length)
            guard length > 0 else { continue }
            let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
            let rawData = UnsafeRawPointer(packet).advanced(by: dataOffset)
            let buffer = UnsafeBufferPointer(
              start: rawData.assumingMemoryBound(to: UInt8.self),
              count: length
            )
            bytes.append(contentsOf: buffer)
          }
          if !bytes.isEmpty {
            byteCollector.append(bytes)
          }
        } == noErr
      )
      defer { MIDIPortDispose(legacyInputPort) }
      #expect(MIDIPortConnectSource(legacyInputPort, port.mcuSourceEndpoint, nil) == noErr)

      let playTap = MCUCodec.encodeButtonTap(.play)
      let deviceQuery = try MCUCodec.encode(.deviceQuery(model: .mackieControl))
      try await port.sendMCU(playTap + [deviceQuery])

      let expectedBytes: [UInt8] = [
        0x90, 0x5E, 0x7F,
        0x90, 0x5E, 0x00,
        0xF0, 0x00, 0x00, 0x66, 0x14, 0x00, 0xF7,
      ]
      let received = await byteCollector.waitForByteCount(expectedBytes.count, timeout: .seconds(2))
      #expect(received == expectedBytes)

      await port.close()
    }

    @Test("receives >64-word inbound SysEx byte-exact through CoreMIDITransportPort")
    func inboundLargeSysExLoopback() async throws {
      let suffix = UUID().uuidString.prefix(8)
      let config = CoreMIDIPortConfiguration(
        clientName: "FaderRelayLargeIn-\(suffix)",
        endpoints: TransportEndpointNames(
          mcuSource: "FaderRelay MCU LargeIn \(suffix)",
          mcuDestination: "FaderRelay MCU LargeIn \(suffix)",
          syncSource: "FaderRelay Sync LargeIn \(suffix)"
        ),
        isPrivate: true
      )
      let port = try CoreMIDITransportPort(configuration: config)

      var peerClient: MIDIClientRef = 0
      #expect(
        MIDIClientCreate("LargeInPeer-\(suffix)" as CFString, nil, nil, &peerClient) == noErr
      )
      defer { MIDIClientDispose(peerClient) }

      var peerOutputPort: MIDIPortRef = 0
      #expect(
        MIDIOutputPortCreate(peerClient, "LargeInOut-\(suffix)" as CFString, &peerOutputPort)
          == noErr
      )
      defer { MIDIPortDispose(peerOutputPort) }

      let largeInboundPayload: [UInt8] = (0..<210).map { UInt8($0 % 0x7F) }
      let expectedFrame = MIDIFrame.sysEx(payload: largeInboundPayload)

      let readerTask = Task<MIDIFrame?, Never> {
        for await frame in port.inboundMCUFrames {
          return frame
        }
        return nil
      }

      try sendFrames(
        [expectedFrame],
        outputPort: peerOutputPort,
        destination: port.mcuDestinationEndpoint
      )

      let timeoutTask = Task {
        try? await Task.sleep(for: .seconds(2))
        await port.close()
      }

      let received = await readerTask.value
      timeoutTask.cancel()
      #expect(received == expectedFrame)
      await port.close()
    }

    @Test("completes full MCU handshake and play confirmation over loopback")
    func inboundFeedbackAndFullHandshakeLoopback() async throws {
      let suffix = UUID().uuidString.prefix(8)
      let config = CoreMIDIPortConfiguration(
        clientName: "FaderRelayTestIn-\(suffix)",
        endpoints: TransportEndpointNames(
          mcuSource: "FaderRelay MCU InTest \(suffix)",
          mcuDestination: "FaderRelay MCU InTest \(suffix)",
          syncSource: "FaderRelay Sync InTest \(suffix)"
        ),
        isPrivate: true
      )
      let port = try CoreMIDITransportPort(configuration: config)
      let controller = TransportController(port: port, confirmationTimeout: .seconds(2))
      await controller.start()

      var peerClient: MIDIClientRef = 0
      #expect(
        MIDIClientCreate("LoopbackSender-\(suffix)" as CFString, nil, nil, &peerClient) == noErr
      )
      defer { MIDIClientDispose(peerClient) }

      var peerOutputPort: MIDIPortRef = 0
      #expect(
        MIDIOutputPortCreate(peerClient, "PeerOut-\(suffix)" as CFString, &peerOutputPort) == noErr
      )
      defer { MIDIPortDispose(peerOutputPort) }

      let mcuReplyCollector = FrameCollector()
      var peerInputPort: MIDIPortRef = 0
      #expect(
        MIDIInputPortCreateWithProtocol(
          peerClient,
          "PeerIn-\(suffix)" as CFString,
          ._1_0,
          &peerInputPort
        ) { eventList, _ in
          mcuReplyCollector.append(words: CoreMIDIEventListBridge.extractWords(from: eventList))
        } == noErr
      )
      defer { MIDIPortDispose(peerInputPort) }
      #expect(MIDIPortConnectSource(peerInputPort, port.mcuSourceEndpoint, nil) == noErr)

      let query = try MCUCodec.encode(.deviceQuery(model: .mackieControl))
      try sendFrames([query], outputPort: peerOutputPort, destination: port.mcuDestinationEndpoint)

      let firstExchange = await mcuReplyCollector.waitForCount(1, timeout: .seconds(2))
      guard let firstFrame = firstExchange.first,
        case .hostConnectionQuery(let model, let serial, let challenge) = MCUCodec.decodeInbound(
          firstFrame
        )
      else {
        Issue.record("Expected Host Connection Query in reply to Device Query")
        await controller.shutdown()
        return
      }

      let validResponse = try MCUHandshake.computeChallengeResponse(challenge)
      let hostReply = try MCUCodec.encode(
        .hostConnectionReply(model: model, serial: serial, response: validResponse)
      )
      try sendFrames(
        [hostReply],
        outputPort: peerOutputPort,
        destination: port.mcuDestinationEndpoint
      )

      let secondExchange = await mcuReplyCollector.waitForCount(2, timeout: .seconds(2))
      let expectedConfirm = try MCUCodec.encode(
        .hostConnectionConfirmation(model: model, serial: serial)
      )
      #expect(secondExchange.count >= 2 && secondExchange[1] == expectedConfirm)

      let destination = port.mcuDestinationEndpoint
      let outputPort = peerOutputPort
      let playTask = Task {
        try await controller.play()
      }

      _ = await mcuReplyCollector.waitForCount(4, timeout: .seconds(2))

      let feedbackFrames: [MIDIFrame] = [
        .noteOn(channel: 0, note: MCUModeLED.smpte.rawValue, velocity: 0x7F),
        .controlChange(channel: 0, controller: 0x40, value: 0x34),
        .noteOn(channel: 0, note: MCUTransportButton.play.rawValue, velocity: 0x7F),
      ]
      try sendFrames(feedbackFrames, outputPort: outputPort, destination: destination)

      let outcome = try await playTask.value
      #expect(outcome.status == .confirmed)
      #expect(outcome.observed.surfaceBound == true)
      #expect(outcome.observed.handshakeConfirmed == true)
      #expect(outcome.observed.playLED == .on)
      #expect(outcome.observed.displayMode == .smpte)
      #expect(outcome.observed.timecodeText == "?????????4")

      await controller.shutdown()
    }

    private func sendFrames(
      _ frames: [MIDIFrame],
      outputPort: MIDIPortRef,
      destination: MIDIEndpointRef
    ) throws {
      try CoreMIDIEventListBridge.withEventList(for: frames) { eventListPointer in
        let status = MIDISendEventList(outputPort, destination, eventListPointer)
        #expect(status == noErr)
      }
    }
  }

  private final class FrameCollector: Sendable {
    private struct Waiter {
      let id: UUID
      let targetCount: Int
      let continuation: CheckedContinuation<[MIDIFrame], Never>
    }

    private struct Storage {
      var decoder = UMPDecoder()
      var frames: [MIDIFrame] = []
      var waiters: [Waiter] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    func append(words: [UInt32]) {
      let readyWaiters: [(CheckedContinuation<[MIDIFrame], Never>, [MIDIFrame])] = lock.withLock {
        storage in
        let decoded = storage.decoder.decode(words: words)
        guard !decoded.isEmpty else { return [] }
        storage.frames.append(contentsOf: decoded)
        var resumed: [(CheckedContinuation<[MIDIFrame], Never>, [MIDIFrame])] = []
        storage.waiters.removeAll { waiter in
          if storage.frames.count >= waiter.targetCount {
            resumed.append((waiter.continuation, storage.frames))
            return true
          }
          return false
        }
        return resumed
      }

      for (continuation, snapshot) in readyWaiters {
        continuation.resume(returning: snapshot)
      }
    }

    func waitForCount(_ count: Int, timeout: Duration) async -> [MIDIFrame] {
      let waiterID = UUID()
      var timeoutTask: Task<Void, Never>?

      let result = await withCheckedContinuation { continuation in
        let immediate: [MIDIFrame]? = lock.withLock { storage in
          if storage.frames.count >= count {
            return storage.frames
          }
          storage.waiters.append(
            Waiter(id: waiterID, targetCount: count, continuation: continuation)
          )
          return nil
        }

        if let immediate {
          continuation.resume(returning: immediate)
          return
        }

        timeoutTask = Task { [weak self] in
          do {
            try await Task.sleep(for: timeout)
          } catch {
            return
          }
          guard let self, !Task.isCancelled else { return }
          let expired: (CheckedContinuation<[MIDIFrame], Never>, [MIDIFrame])? = self.lock.withLock
          { storage in
            guard let index = storage.waiters.firstIndex(where: { $0.id == waiterID }) else {
              return nil
            }
            let waiter = storage.waiters.remove(at: index)
            return (waiter.continuation, storage.frames)
          }
          if let (continuation, snapshot) = expired {
            continuation.resume(returning: snapshot)
          }
        }
      }

      timeoutTask?.cancel()
      return result
    }
  }

  private final class LegacyByteCollector: Sendable {
    private struct Waiter {
      let id: UUID
      let targetCount: Int
      let continuation: CheckedContinuation<[UInt8], Never>
    }

    private struct Storage {
      var bytes: [UInt8] = []
      var waiters: [Waiter] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    func append(_ newBytes: [UInt8]) {
      let readyWaiters: [(CheckedContinuation<[UInt8], Never>, [UInt8])] = lock.withLock {
        storage in
        storage.bytes.append(contentsOf: newBytes)
        var resumed: [(CheckedContinuation<[UInt8], Never>, [UInt8])] = []
        storage.waiters.removeAll { waiter in
          if storage.bytes.count >= waiter.targetCount {
            resumed.append((waiter.continuation, storage.bytes))
            return true
          }
          return false
        }
        return resumed
      }

      for (continuation, snapshot) in readyWaiters {
        continuation.resume(returning: snapshot)
      }
    }

    func waitForByteCount(_ count: Int, timeout: Duration) async -> [UInt8] {
      let waiterID = UUID()
      var timeoutTask: Task<Void, Never>?

      let result = await withCheckedContinuation { continuation in
        let immediate: [UInt8]? = lock.withLock { storage in
          if storage.bytes.count >= count {
            return storage.bytes
          }
          storage.waiters.append(
            Waiter(id: waiterID, targetCount: count, continuation: continuation)
          )
          return nil
        }

        if let immediate {
          continuation.resume(returning: immediate)
          return
        }

        timeoutTask = Task { [weak self] in
          do {
            try await Task.sleep(for: timeout)
          } catch {
            return
          }
          guard let self, !Task.isCancelled else { return }
          let expired: (CheckedContinuation<[UInt8], Never>, [UInt8])? = self.lock.withLock {
            storage in
            guard let index = storage.waiters.firstIndex(where: { $0.id == waiterID }) else {
              return nil
            }
            let waiter = storage.waiters.remove(at: index)
            return (waiter.continuation, storage.bytes)
          }
          if let (continuation, snapshot) = expired {
            continuation.resume(returning: snapshot)
          }
        }
      }

      timeoutTask?.cancel()
      return result
    }
  }
#endif
