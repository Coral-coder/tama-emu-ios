import Foundation
import Network

/// Where the iPhone comes in: a listener on the home network that only takes a connection made
/// with this TV's key (the iPhone has it from iCloud).
final class PhoneServer {
  let pairing: TvPairing
  private var listener: NWListener?
  private var channel: TvChannel?
  private var up: TvChannel?
  private var on = false

  /// All on the main queue.
  var onConnected: ((@escaping (TvMessage) -> Void) -> Void)?
  var onMessage: ((TvMessage) -> Void)?
  var onGone: (() -> Void)?
  /// It listens; the port may be another one.
  var onReady: (() -> Void)?
  private(set) var port: UInt16 = TvPairing.port

  init(_ pairing: TvPairing) { self.pairing = pairing }

  func start() {
    on = true
    if listener == nil { listen(TvPairing.port) }
  }

  func stop() {
    on = false
    listener?.stateUpdateHandler = nil
    listener?.cancel()
    listener = nil
    channel?.close()
    channel = nil
    up?.close()
  }

  private func listen(_ wanted: UInt16) {
    let p = TvChannel.parameters(pairing)
    p.allowLocalEndpointReuse = true
    guard let l = try? NWListener(using: p, on: NWEndpoint.Port(rawValue: wanted) ?? .any) else { return again(0) }
    l.service = NWListener.Service(name: pairing.serviceName, type: TvPairing.service)
    l.stateUpdateHandler = { [weak self, weak l] s in
      guard let self = self, self.listener === l else { return }
      switch s {
      case .ready:
        self.port = l?.port?.rawValue ?? wanted
        self.onReady?()
      case .failed:
        l?.cancel()
        self.listener = nil
        self.again(0) // the usual port is taken: any other (the iPhone finds it by name)
      default: break
      }
    }
    l.newConnectionHandler = { [weak self] c in self?.accept(c) }
    listener = l
    l.start(queue: .main)
  }

  private func again(_ port: UInt16) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      guard let self = self, self.on, self.listener == nil else { return }
      self.listen(port)
    }
  }

  private func accept(_ c: NWConnection) {
    let ch = TvChannel(c, queue: .main)
    channel?.close()
    channel = ch
    ch.onReady = { [weak self, weak ch] in
      // it knows the key: this is the iPhone; an older connection of it is over
      guard let self = self, let ch = ch, self.channel === ch else { return }
      self.channel = nil
      self.up?.close()
      self.up = ch
      self.onConnected? { [weak ch] m in ch?.send(m) }
    }
    ch.onMessage = { [weak self, weak ch] m in
      guard let self = self, self.up === ch else { return }
      self.onMessage?(m)
    }
    ch.onClosed = { [weak self, weak ch] _ in
      guard let self = self else { return }
      if self.channel === ch { self.channel = nil }
      if self.up === ch {
        self.up = nil
        self.onGone?()
      }
    }
    ch.start()
  }

  /// This TV's address on the home network.
  static func address() -> String {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return "" }
    defer { freeifaddrs(list) }
    var found: [String: String] = [:]
    for i in sequence(first: first, next: { $0.pointee.ifa_next }) {
      guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
      found[String(cString: i.pointee.ifa_name)] = String(cString: host)
    }
    return found["en0"] ?? found["en1"] ?? found.first { $0.key.hasPrefix("en") }?.value ?? ""
  }
}
