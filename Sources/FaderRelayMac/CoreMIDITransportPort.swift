import FaderRelayCore
import Foundation

#if os(macOS)
  import CoreMIDI
  import Darwin
  import os

  public enum CoreMIDITransportError: Error, Equatable, Sendable {
    case osStatusFailed(operation: String, status: OSStatus)
    case portClosed
    case eventListOverflow
  }

  public struct CoreMIDIPortConfiguration: Equatable, Sendable {
    public let clientName: String
    public let endpoints: TransportEndpointNames
    public let isPrivate: Bool
    public let mcuSourceUniqueID: MIDIUniqueID?
    public let mcuDestinationUniqueID: MIDIUniqueID?
    public let syncSourceUniqueID: MIDIUniqueID?

    public init(
      clientName: String = "FaderRelay",
      endpoints: TransportEndpointNames = TransportEndpointNames(),
      isPrivate: Bool = false,
      mcuSourceUniqueID: MIDIUniqueID? = 0x4652_0101,
      mcuDestinationUniqueID: MIDIUniqueID? = 0x4652_0102,
      syncSourceUniqueID: MIDIUniqueID? = 0x4652_0103
    ) {
      self.clientName = clientName
      self.endpoints = endpoints
      self.isPrivate = isPrivate
      self.mcuSourceUniqueID = mcuSourceUniqueID
      self.mcuDestinationUniqueID = mcuDestinationUniqueID
      self.syncSourceUniqueID = syncSourceUniqueID
    }
  }

  public final class CoreMIDITransportPort: MIDITransportPort, Sendable {
    private struct EndpointState {
      var client: MIDIClientRef = 0
      var mcuSource: MIDIEndpointRef = 0
      var mcuDestination: MIDIEndpointRef = 0
      var syncSource: MIDIEndpointRef = 0
      var closed: Bool = false
    }

    public let endpointNames: TransportEndpointNames
    public let inboundMCUFrames: AsyncStream<MIDIFrame>

    private let state: OSAllocatedUnfairLock<EndpointState>
    private let inboundContinuation: AsyncStream<MIDIFrame>.Continuation

    public init(configuration: CoreMIDIPortConfiguration = CoreMIDIPortConfiguration()) throws {
      self.endpointNames = configuration.endpoints

      var capturedContinuation: AsyncStream<MIDIFrame>.Continuation?
      self.inboundMCUFrames = AsyncStream<MIDIFrame> { continuation in
        capturedContinuation = continuation
      }
      guard let continuation = capturedContinuation else {
        throw CoreMIDITransportError.portClosed
      }
      self.inboundContinuation = continuation

      let decoderLock = OSAllocatedUnfairLock(initialState: UMPDecoder())

      var client: MIDIClientRef = 0
      let clientStatus = MIDIClientCreate(configuration.clientName as CFString, nil, nil, &client)
      guard clientStatus == noErr else {
        continuation.finish()
        throw CoreMIDITransportError.osStatusFailed(
          operation: "MIDIClientCreate",
          status: clientStatus
        )
      }

      var mcuSource: MIDIEndpointRef = 0
      let mcuSourceStatus = MIDISourceCreateWithProtocol(
        client,
        configuration.endpoints.mcuSource as CFString,
        ._1_0,
        &mcuSource
      )
      guard mcuSourceStatus == noErr else {
        MIDIClientDispose(client)
        continuation.finish()
        throw CoreMIDITransportError.osStatusFailed(
          operation: "MIDISourceCreateWithProtocol(mcu)",
          status: mcuSourceStatus
        )
      }

      var syncSource: MIDIEndpointRef = 0
      let syncSourceStatus = MIDISourceCreateWithProtocol(
        client,
        configuration.endpoints.syncSource as CFString,
        ._1_0,
        &syncSource
      )
      guard syncSourceStatus == noErr else {
        MIDIEndpointDispose(mcuSource)
        MIDIClientDispose(client)
        continuation.finish()
        throw CoreMIDITransportError.osStatusFailed(
          operation: "MIDISourceCreateWithProtocol(sync)",
          status: syncSourceStatus
        )
      }

      var mcuDestination: MIDIEndpointRef = 0
      let mcuDestStatus = MIDIDestinationCreateWithProtocol(
        client,
        configuration.endpoints.mcuDestination as CFString,
        ._1_0,
        &mcuDestination
      ) { eventListPointer, _ in
        let words = CoreMIDIEventListBridge.extractWords(from: eventListPointer)
        guard !words.isEmpty else { return }
        let frames = decoderLock.withLock { decoder in
          decoder.decode(words: words)
        }
        for frame in frames {
          continuation.yield(frame)
        }
      }
      guard mcuDestStatus == noErr else {
        MIDIEndpointDispose(syncSource)
        MIDIEndpointDispose(mcuSource)
        MIDIClientDispose(client)
        continuation.finish()
        throw CoreMIDITransportError.osStatusFailed(
          operation: "MIDIDestinationCreateWithProtocol(mcu)",
          status: mcuDestStatus
        )
      }

      do {
        try Self.configureEndpointProperties(
          endpoint: mcuSource,
          uniqueID: configuration.isPrivate ? nil : configuration.mcuSourceUniqueID,
          isPrivate: configuration.isPrivate
        )
        try Self.configureEndpointProperties(
          endpoint: mcuDestination,
          uniqueID: configuration.isPrivate ? nil : configuration.mcuDestinationUniqueID,
          isPrivate: configuration.isPrivate
        )
        try Self.configureEndpointProperties(
          endpoint: syncSource,
          uniqueID: configuration.isPrivate ? nil : configuration.syncSourceUniqueID,
          isPrivate: configuration.isPrivate
        )
      } catch {
        MIDIEndpointDispose(mcuDestination)
        MIDIEndpointDispose(syncSource)
        MIDIEndpointDispose(mcuSource)
        MIDIClientDispose(client)
        continuation.finish()
        throw error
      }

      self.state = OSAllocatedUnfairLock(
        initialState: EndpointState(
          client: client,
          mcuSource: mcuSource,
          mcuDestination: mcuDestination,
          syncSource: syncSource,
          closed: false
        )
      )
    }

    deinit {
      disposeResources()
    }

    public var mcuSourceEndpoint: MIDIEndpointRef {
      state.withLock { $0.mcuSource }
    }

    public var mcuDestinationEndpoint: MIDIEndpointRef {
      state.withLock { $0.mcuDestination }
    }

    public var syncSourceEndpoint: MIDIEndpointRef {
      state.withLock { $0.syncSource }
    }

    public func sendMCU(_ frames: [MIDIFrame]) async throws {
      guard !frames.isEmpty else { return }
      try state.withLock { current in
        guard !current.closed, current.mcuSource != 0 else {
          throw CoreMIDITransportError.portClosed
        }
        try CoreMIDIEventListBridge.send(frames: frames, from: current.mcuSource)
      }
    }

    public func sendSync(_ frames: [MIDIFrame]) async throws {
      guard !frames.isEmpty else { return }
      try state.withLock { current in
        guard !current.closed, current.syncSource != 0 else {
          throw CoreMIDITransportError.portClosed
        }
        try CoreMIDIEventListBridge.send(frames: frames, from: current.syncSource)
      }
    }

    public func close() async {
      disposeResources()
    }

    private func disposeResources() {
      let didClose = state.withLock { current -> Bool in
        guard !current.closed else { return false }
        current.closed = true
        if current.mcuDestination != 0 {
          MIDIEndpointDispose(current.mcuDestination)
          current.mcuDestination = 0
        }
        if current.syncSource != 0 {
          MIDIEndpointDispose(current.syncSource)
          current.syncSource = 0
        }
        if current.mcuSource != 0 {
          MIDIEndpointDispose(current.mcuSource)
          current.mcuSource = 0
        }
        if current.client != 0 {
          MIDIClientDispose(current.client)
          current.client = 0
        }
        return true
      }
      if didClose {
        inboundContinuation.finish()
      }
    }

    private static func configureEndpointProperties(
      endpoint: MIDIEndpointRef,
      uniqueID: MIDIUniqueID?,
      isPrivate: Bool
    ) throws {
      MIDIObjectSetStringProperty(endpoint, kMIDIPropertyManufacturer, "FaderRelay" as CFString)
      if isPrivate {
        let status = MIDIObjectSetIntegerProperty(endpoint, kMIDIPropertyPrivate, 1)
        guard status == noErr else {
          throw CoreMIDITransportError.osStatusFailed(
            operation: "MIDIObjectSetIntegerProperty(kMIDIPropertyPrivate)",
            status: status
          )
        }
      }
      if let uniqueID {
        let status = MIDIObjectSetIntegerProperty(endpoint, kMIDIPropertyUniqueID, uniqueID)
        if status == kMIDIIDNotUnique {
          MIDIObjectRemoveProperty(endpoint, kMIDIPropertyUniqueID)
        }
      }
    }
  }

  public enum CoreMIDIEventListBridge {
    public static func extractWords(from eventListPointer: UnsafePointer<MIDIEventList>) -> [UInt32]
    {
      var collected: [UInt32] = []
      for packetPointer in eventListPointer.unsafeSequence() {
        let words = MIDIEventPacket.WordCollection(packetPointer)
        collected.reserveCapacity(collected.count + words.count)
        for word in words {
          collected.append(word)
        }
      }
      return collected
    }

    public static func withEventList(
      for frames: [MIDIFrame],
      timestamp: MIDITimeStamp = mach_absolute_time(),
      _ body: (UnsafePointer<MIDIEventList>) throws -> Void
    ) throws {
      var packets: [[UInt32]] = []
      var totalWords = 0
      for frame in frames {
        let encoded = try UMPCodec.encode(frame)
        var offset = 0
        while offset < encoded.count {
          let messageType = UInt8((encoded[offset] >> 28) & 0x0F)
          let packetWords = UMPCodec.wordCount(forMessageType: messageType)
          guard offset + packetWords <= encoded.count else {
            throw CoreMIDITransportError.eventListOverflow
          }
          packets.append(Array(encoded[offset..<(offset + packetWords)]))
          totalWords += packetWords
          offset += packetWords
        }
      }

      let byteCapacity = max(
        1024,
        MemoryLayout<MIDIEventList>.size
          + packets.count * MemoryLayout<MIDIEventPacket>.stride
          + totalWords * MemoryLayout<UInt32>.stride
      )
      let rawBuffer = UnsafeMutableRawPointer.allocate(
        byteCount: byteCapacity,
        alignment: MemoryLayout<MIDIEventList>.alignment
      )
      defer { rawBuffer.deallocate() }
      rawBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: byteCapacity)

      let eventListPointer = rawBuffer.bindMemory(to: MIDIEventList.self, capacity: 1)
      var currentPacket: UnsafeMutablePointer<MIDIEventPacket>? = MIDIEventListInit(
        eventListPointer,
        ._1_0
      )

      for packetWords in packets {
        guard let packet = currentPacket else {
          throw CoreMIDITransportError.eventListOverflow
        }
        currentPacket = packetWords.withUnsafeBufferPointer { buffer in
          guard let baseAddress = buffer.baseAddress else { return nil }
          return MIDIEventListAdd(
            eventListPointer,
            byteCapacity,
            packet,
            timestamp,
            buffer.count,
            baseAddress
          )
        }
        guard currentPacket != nil else {
          throw CoreMIDITransportError.eventListOverflow
        }
      }

      try body(UnsafePointer(eventListPointer))
    }

    public static func send(frames: [MIDIFrame], from source: MIDIEndpointRef) throws {
      guard !frames.isEmpty else { return }
      try withEventList(for: frames, timestamp: mach_absolute_time()) { eventListPointer in
        let status = MIDIReceivedEventList(source, eventListPointer)
        guard status == noErr else {
          throw CoreMIDITransportError.osStatusFailed(
            operation: "MIDIReceivedEventList",
            status: status
          )
        }
      }
    }
  }
#endif
