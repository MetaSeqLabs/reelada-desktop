// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Foundation

/// Signal only a fixed transport offer after the socket is listening. RPC bytes
/// can leave this object only via the pinned connection, never via rendezvous.
actor TCPBackup: PeerTransporting {
  nonisolated let kind: PeerTransportKind = .tcp
  nonisolated let events: AsyncStream<PeerTransportEvent>
  private let tcp: ReverseTCPTransport
  private let signal: WebRTCSignalingClient
  private var stopped = false

  init(tcp: ReverseTCPTransport, signal: WebRTCSignalingClient) {
    self.tcp = tcp
    events = tcp.events
    self.signal = signal
  }

  func connect(ticket: PeerSessionTicket) async throws {
    do {
      try await signal.connect(ticket: ticket)
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      try await withThrowingTaskGroup(of: Void.self) { group in
        let (stream, sink) = AsyncStream<Void>.makeStream()
        group.addTask { [tcp] in
          defer { sink.finish() }
          try await tcp.connect(ticket: ticket) { _ in sink.yield(()) }
        }
        group.addTask { [signal] in
          for await _ in stream {
            try Task.checkCancellation()
            try await signal.send(ReverseTCPTransport.offer)
            return
          }
        }
        while try await group.next() != nil {}
      }
      await signal.close()
      try Task.checkCancellation()
    } catch {
      await close(reason: .transportFailure)
      throw error
    }
  }

  func send(_ data: Data) async throws { try await tcp.send(data) }

  func close(reason: PeerTransportCloseReason) async {
    stopped = true
    await tcp.close(reason: reason)
    await signal.close()
  }
}
