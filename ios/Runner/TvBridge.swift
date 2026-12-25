import Flutter
import Foundation
import Network
import UIKit

/// The phone side of the Apple TV link (channel tama/tv). The TV leaves its name on the home network
/// and its key in the user's iCloud; the phone finds it there by itself and keeps an encrypted
/// connection to it while both apps run. The TV gets a game's ROM over it, and what the two write
/// into iCloud they also tell each other here, so it is there at once.
final class TvBridge: NSObject {
  static weak var shared: TvBridge?

  private let channel: FlutterMethodChannel
  private var pairing: TvPairing?
  private var known: [TvPairing] = []
  private var browser: NWBrowser?
  private var found: NWEndpoint?
  private var link: TvChannel?
  private var up = false
  private var byAddress = false
  private var listening = false
  private var tries = 0
  private var retry: DispatchWorkItem?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "tama/tv", binaryMessenger: messenger)
    super.init()
    TvBridge.shared = self
    whichTV()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.look(fresh: true)
    }
  }

  // ---- which TV ----

  /// The TV that told iCloud last where it is. With several, each is taken in turn as it changes.
  func whichTV() {
    guard let box = CloudBridge.shared?.box else { return }
    let all = box.keys().filter { $0.hasPrefix("tv/") }.compactMap { k in box.get(k).flatMap { String(data: $0, encoding: .utf8) }.flatMap(URL.init(string:)).flatMap(TvPairing.init(url:)) }
    let seen = all.filter { p in !known.contains(p) }
    known = all
    guard let p = seen.last ?? (pairing == nil ? all.last : nil), p != pairing else { return }
    drop()
    pairing = p
    look(fresh: true)
  }

  // ---- finding it and connecting ----

  /// Looks for the TV (nothing happens, and no permission is asked, before a TV has told iCloud of
  /// itself). [fresh]: from the start, with a new search and new tries of its address.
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
    if found != nil || tries > 0 { connect() } else { again() }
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
      CloudBridge.shared?.box.link("tv") { [weak c] k, v in c?.send(TvMessage("key", ["key": k], body: v)) }
    }
    c.onMessage = { [weak self, weak c] m in
      guard let self = self, self.link === c else { return }
      switch m.type {
      case "key":
        if let k = m.string("key"), let v = m.body { CloudBridge.shared?.box.hear(k, v, from: "tv") }
      case "rom":
        if let id = m.string("id") { self.sendRom(id, c) }
      default: break
      }
    }
    c.onClosed = { [weak self, weak c] _ in
      guard let self = self, self.link === c else { return }
      self.link = nil
      if self.up {
        self.up = false
        CloudBridge.shared?.box.link("tv", nil)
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
      CloudBridge.shared?.box.link("tv", nil)
    }
  }

  // ---- a game's ROM ----

  /// The app knows where the ROM is; it goes to the TV straight from its file.
  private func sendRom(_ id: String, _ c: TvChannel?) {
    channel.invokeMethod("rom", arguments: id) { [weak c] r in
      guard let a = r as? [String: Any], let path = a["path"] as? String, let rev = a["rev"] as? String,
            let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return }
      c?.send(TvMessage("rom", ["id": id, "rev": rev], body: d))
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      listening = true
      whichTV()
      look(fresh: true)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
