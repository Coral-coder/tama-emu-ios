import Flutter
import Foundation
import Network
import UIKit

/// The phone side of the Apple TV link (channel tama/tv): the code on the TV is read with the
/// Camera app and opens Tama with the TV's address and key; from then on the phone finds the TV on
/// the home network by itself and keeps an encrypted connection to it while both apps run. What is
/// said over it is decided in lib/services/tv.dart; this carries it.
final class TvBridge: NSObject {
  static weak var shared: TvBridge?
  /// A code read before the app was up.
  private static var early: TvPairing?

  private let channel: FlutterMethodChannel
  private var pairing: TvPairing?
  private var browser: NWBrowser?
  private var found: NWEndpoint?
  private var link: TvChannel?
  private var up = false
  private var byAddress = false
  private var listening = false
  private var tries = 0
  private var retry: DispatchWorkItem?
  /// Set while a code was just read: when the TV does not answer, it is said.
  private var pairingUntil: Date?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "tama/tv", binaryMessenger: messenger)
    super.init()
    TvBridge.shared = self
    pairing = TvBridge.load()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.look(fresh: true)
    }
  }

  /// Takes the link when it is a TV's code. Called by the scene, also before the app is up.
  static func takes(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == TvPairing.scheme else { return false }
    guard let p = TvPairing(url: url) else { return true }
    if let s = shared { s.pair(p) } else { early = p }
    return true
  }

  private func pair(_ p: TvPairing) {
    pairing = p
    TvBridge.store(p)
    drop()
    pairingUntil = Date().addingTimeInterval(20)
    look(fresh: true)
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.pairingFailed(p) }
  }

  private func pairingFailed(_ p: TvPairing) {
    guard pairingUntil != nil, pairing == p, !up else { return }
    pairingUntil = nil
    let a = UIAlertController(title: "The Apple TV did not answer", message: "Tama on the iPhone and on the Apple TV have to be on the same network, and Tama needs Local Network switched on in Settings.", preferredStyle: .alert)
    a.addAction(UIAlertAction(title: "Settings", style: .default) { _ in
      if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    })
    a.addAction(UIAlertAction(title: "OK", style: .cancel))
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
    var top = window?.rootViewController
    while let n = top?.presentedViewController { top = n }
    top?.present(a, animated: true)
  }

  // ---- which TV ----

  private static func load() -> TvPairing? {
    guard let u = UserDefaults.standard.string(forKey: "tama.tv.pairing").flatMap(URL.init(string:)) else { return nil }
    return TvPairing(url: u)
  }

  private static func store(_ p: TvPairing) {
    UserDefaults.standard.set(p.url?.absoluteString, forKey: "tama.tv.pairing")
  }

  // ---- finding it and connecting ----

  /// Looks for the TV (nothing happens, and no permission is asked, before a code was read).
  /// [fresh]: from the start, with a new search and new tries of the address on the code.
  private func look(fresh: Bool = false) {
    guard listening, pairing != nil, link == nil else { return }
    if fresh {
      tries = 0
      if found == nil {
        browser?.cancel()
        browser = nil
      }
    }
    if browser == nil { browse() }
    if found != nil || pairingUntil != nil || tries > 0 { connect() } else { again() }
  }

  /// The TV answers by its name the moment its app is opened, whenever that is.
  private func browse() {
    let b = NWBrowser(for: .bonjour(type: TvPairing.service, domain: nil), using: .tcp)
    b.browseResultsChangedHandler = { [weak self, weak b] results, _ in
      guard let self = self, self.browser === b else { return }
      self.found = results.first {
        if case .service(let name, _, _, _) = $0.endpoint { return name == self.pairing?.serviceName }
        return false
      }?.endpoint
      guard self.found != nil else { return }
      self.tries = 0
      if self.link != nil, self.byAddress, !self.up {
        // the old address was being tried: the name is the better way
        let c = self.link
        self.link = nil
        c?.close()
      }
      self.connect()
    }
    b.stateUpdateHandler = { [weak self, weak b] s in
      guard case .failed = s, let self = self, self.browser === b else { return }
      b?.cancel()
      self.browser = nil
      self.again()
    }
    browser = b
    b.start(queue: .main)
  }

  /// Another try in two seconds, five times; after that the search by name goes on alone.
  private func again() {
    guard listening, pairing != nil, link == nil, tries < 5 else { return }
    tries += 1
    retry?.cancel()
    let w = DispatchWorkItem { [weak self] in self?.look() }
    retry = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
  }

  private func connect() {
    guard link == nil, let p = pairing else { return }
    let to: NWEndpoint
    if let f = found {
      to = f
      byAddress = false
    } else {
      guard !p.host.isEmpty, let port = NWEndpoint.Port(rawValue: p.port) else { return again() }
      to = .hostPort(host: NWEndpoint.Host(p.host), port: port)
      byAddress = true
    }
    retry?.cancel()
    let c = TvChannel(NWConnection(to: to, using: TvChannel.parameters(p)), queue: .main)
    link = c
    c.onReady = { [weak self, weak c] in
      guard let self = self, self.link === c else { return }
      self.up = true
      self.tries = 0
      self.pairingUntil = nil
      self.channel.invokeMethod("up", arguments: nil)
    }
    c.onMessage = { [weak self, weak c] m in
      guard let self = self, self.link === c else { return }
      guard let j = try? JSONSerialization.data(withJSONObject: m.head), let s = String(data: j, encoding: .utf8) else { return }
      var a: [String: Any] = ["head": s]
      if let b = m.body { a["body"] = FlutterStandardTypedData(bytes: b) }
      self.channel.invokeMethod("message", arguments: a)
    }
    c.onClosed = { [weak self, weak c] _ in
      guard let self = self, self.link === c else { return }
      self.link = nil
      if self.up {
        self.up = false
        self.channel.invokeMethod("down", arguments: nil)
      }
      self.again()
    }
    c.start()
    // a connection that never gets anywhere (the TV asleep, another network) is given up
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in
      guard let self = self, let c = c, self.link === c, !self.up else { return }
      c.close("no answer")
    }
  }

  /// Lets go of the TV connected so far.
  private func drop() {
    retry?.cancel()
    found = nil
    browser?.cancel()
    browser = nil
    let c = link
    link = nil
    c?.close()
    if up {
      up = false
      channel.invokeMethod("down", arguments: nil)
    }
  }

  // ---- the app's side ----

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      listening = true
      if let p = TvBridge.early {
        TvBridge.early = nil
        pair(p)
      } else {
        look(fresh: true)
      }
      result(pairing != nil)
    case "look":
      look(fresh: true)
      result(up)
    case "send":
      let a = call.arguments as? [String: Any] ?? [:]
      guard up, let c = link, let s = a["head"] as? String,
            let h = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else { return result(false) }
      var body: Data?
      if let path = a["file"] as? String {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return result(false) }
        body = d
      } else if let d = a["body"] as? FlutterStandardTypedData {
        body = d.data
      }
      c.send(TvMessage(head: h, body: body)) { ok in DispatchQueue.main.async { result(ok) } }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
