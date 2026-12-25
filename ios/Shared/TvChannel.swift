import CryptoKit
import Foundation
import Network
import Security

/// One encrypted connection between the iPhone and the Apple TV, carrying [TvMessage]s.
/// Both ends know the key from the code on the TV (TLS with a pre-shared key): nobody else on the
/// network can connect or read along.
final class TvChannel {
  private let connection: NWConnection
  private let queue: DispatchQueue
  private let reader = TvReader()
  private var closed = false

  /// Called on the queue given: ready, a message, closed (once).
  var onReady: (() -> Void)?
  var onMessage: ((TvMessage) -> Void)?
  var onClosed: ((String) -> Void)?

  init(_ connection: NWConnection, queue: DispatchQueue) {
    self.connection = connection
    self.queue = queue
  }

  static func parameters(_ p: TvPairing) -> NWParameters {
    let tls = NWProtocolTLS.Options()
    let code = HMAC<SHA256>.authenticationCode(for: Data(p.id.utf8), using: SymmetricKey(data: p.key))
    let psk = Data(code).withUnsafeBytes { DispatchData(bytes: $0) }
    let name = Data(("tama-" + p.id).utf8).withUnsafeBytes { DispatchData(bytes: $0) }
    let o = tls.securityProtocolOptions
    sec_protocol_options_add_pre_shared_key(o, psk as __DispatchData, name as __DispatchData)
    // TLS_PSK_WITH_AES_128_GCM_SHA256: the pre-shared key suites are TLS 1.2
    sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: 0x00A8)!)
    sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    // the other side switched off or gone from the network is noticed within about ten seconds
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 4
    tcp.keepaliveInterval = 2
    tcp.keepaliveCount = 3
    tcp.connectionTimeout = 8
    return NWParameters(tls: tls, tcp: tcp)
  }

  func start() {
    connection.stateUpdateHandler = { [weak self] s in
      guard let self = self else { return }
      switch s {
      case .ready:
        self.onReady?()
        self.receive()
      case .failed(let e): self.close("\(e)")
      case .cancelled: self.close("closed")
      default: break
      }
    }
    connection.start(queue: queue)
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, e in
      guard let self = self, !self.closed else { return }
      if let d = d, !d.isEmpty {
        do {
          for m in try self.reader.feed(d) {
            self.onMessage?(m)
            if self.closed { return }
          }
        } catch {
          return self.close("garbled")
        }
      }
      if done || e != nil { return self.close(e.map { "\($0)" } ?? "ended") }
      self.receive()
    }
  }

  /// Sends a message; [done] says whether it left this device.
  func send(_ m: TvMessage, done: ((Bool) -> Void)? = nil) {
    guard !closed, let d = m.encoded() else {
      done?(false)
      return
    }
    connection.send(content: d, completion: .contentProcessed { e in done?(e == nil) })
  }

  func close(_ why: String = "closed") {
    guard !closed else { return }
    closed = true
    connection.stateUpdateHandler = nil
    connection.cancel()
    onClosed?(why)
    onReady = nil
    onMessage = nil
    onClosed = nil
  }
}
