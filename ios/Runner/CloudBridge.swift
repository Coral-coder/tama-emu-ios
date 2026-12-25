import Flutter
import Foundation
import UIKit

/// The iPhone's side of the one Tama in iCloud (channel tama/cloud, ios/Shared/CloudTama.swift).
/// lib/services/cloud.dart says what happens to the games; this knows which save is the newest and
/// who has a game.
final class CloudBridge: NSObject {
  static weak var shared: CloudBridge?

  private let channel: FlutterMethodChannel
  let box: RelayBox
  private let cloud: CloudTama
  /// Games being opened: whom they are waited for, and what goes on then.
  private var waiting: [String: (CloudTama.Before, () -> Void)] = [:]
  private var told = false
  private var listening = false // the app takes saves for its backups

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "tama/cloud", binaryMessenger: messenger)
    let home = HomeBox()
    var news: () -> Void = {}
    box = RelayBox(sky: SkyBox(changed: { news() }), home: home)
    cloud = CloudTama(me: home.me, name: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone", box: box, memory: home)
    super.init()
    CloudBridge.shared = self
    news = { [weak self] in self?.changed() }
    box.onNews = { [weak self] in self?.changed() }
    cloud.putAside = { [weak self] id, save, _ in
      self?.channel.invokeMethod("aside", arguments: ["id": id, "from": "another device", "save": FlutterStandardTypedData(bytes: save)])
    }
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.cloud.look()
      self?.changed()
    }
  }

  /// Something of another device came in.
  private func changed() {
    for (id, w) in waiting where !cloud.waits(id, for: w.0) {
      waiting[id] = nil
      w.1()
    }
    guard !told else { return }
    // many keys come one after the other: said once
    told = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      guard let self = self else { return }
      self.told = false
      self.collect()
      TvBridge.shared?.whichTV()
      self.channel.invokeMethod("changed", arguments: nil)
    }
  }

  private func collect() {
    guard listening else { return }
    for (a, d) in cloud.collectAside() {
      channel.invokeMethod("aside", arguments: ["id": a.id, "from": a.from, "save": FlutterStandardTypedData(bytes: d)])
    }
  }

  private func facts(_ a: [String: Any]) -> CloudTama.Record {
    CloudTama.Record(id: a["id"] as? String ?? "", name: a["name"] as? String ?? "", key: (a["key"] as? NSNumber)?.uint32Value ?? 0,
                     keep: (a["keep"] as? NSNumber)?.uint32Value ?? 0, nanny: a["nanny"] as? Bool ?? false, careAt: (a["careAt"] as? NSNumber)?.doubleValue ?? 0,
                     rom: a["rom"] as? String ?? "", version: .init(), at: 0, save: Data())
  }

  private func place(_ a: [String: Any]) -> CloudTama.Place {
    let p = CloudTama.Place(rawValue: a["on"] as? Int ?? 0) ?? .left
    return p == .onScreen && UIApplication.shared.applicationState == .background ? .behind : p
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let a = call.arguments as? [String: Any] ?? [:]
    let id = a["id"] as? String ?? ""
    let file = URL(fileURLWithPath: a["path"] as? String ?? "/")
    switch call.method {
    case "start":
      listening = true
      collect()
      result(nil)
    case "onScreen":
      result(UIApplication.shared.applicationState != .background)
    case "status":
      // who has which game (nothing for a game that is this iPhone's or nobody's)
      var out: [String: Any] = [:]
      for g in a["games"] as? [String] ?? [] {
        if let h = cloud.holder(g), h.device != cloud.me, h.on != .left { out[g] = ["by": h.name, "on": h.on.rawValue] }
      }
      result(out)
    case "brings":
      result(cloud.brings(id, here: try? Data(contentsOf: file)))
    case "open":
      // the game is this iPhone's from now on; answered when it is here, on its newest save
      let g = facts(a)
      let go = { [weak self] in
        guard let self = self else { return result(nil) }
        self.arrive(g, file, result)
      }
      guard let b = cloud.claim(id, place(a)) else { return go() }
      waiting[id] = (b, go)
      DispatchQueue.main.asyncAfter(deadline: .now() + TamaSeat.patience) { [weak self] in
        guard let self = self, let w = self.waiting[id], w.0 == b else { return }
        self.cloud.gaveUp(id, on: b)
        self.waiting[id] = nil
        w.1()
      }
    case "saved":
      if let d = try? Data(contentsOf: file) { cloud.saved(d, facts(a), played: (a["played"] as? NSNumber)?.doubleValue ?? 0) }
      result(nil)
    case "tell":
      if let d = try? Data(contentsOf: file) { cloud.tell(d, facts(a)) }
      result(nil)
    case "reset":
      cloud.reset(id)
      result(nil)
    case "place":
      cloud.place(id, place(a))
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func arrive(_ g: CloudTama.Record, _ file: URL, _ result: FlutterResult) {
    var out: [String: Any] = [:]
    let here = try? Data(contentsOf: file)
    if let r = cloud.newer(g.id, here: here), let d = Packed.open(r.save) {
      do {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: file, options: .atomic)
        out["came"] = true
      } catch {
        return result(FlutterError(code: "save", message: "The save from iCloud could not be written: \(error.localizedDescription)", details: nil))
      }
    }
    if let c = cloud.care(g.id), c.at > g.careAt {
      out["keep"] = Int(c.keep)
      out["nanny"] = c.nanny
      out["careAt"] = c.at
    }
    result(out)
  }
}
