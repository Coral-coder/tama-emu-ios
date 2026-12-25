import Flutter
import Foundation
import WatchConnectivity

/// The phone side of the Apple Watch link (channel tama/watch): sends a game's ROM to the watch,
/// and what each writes into iCloud the other hears at once. (Saves as files came from the first
/// versions of the watch app.)
final class WatchBridge: NSObject, WCSessionDelegate {
  private let channel: FlutterMethodChannel
  private let inbox: URL
  private var pending: [[String: Any]] = []
  private var near: NearLink?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "tama/watch", binaryMessenger: messenger)
    inbox = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("watch-inbox", isDirectory: true)
    try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    if WCSession.isSupported() {
      if let box = CloudBridge.shared?.box { near = NearLink(box, to: "watch") }
      WCSession.default.delegate = self
      WCSession.default.activate()
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "status":
      guard WCSession.isSupported() else { return result(["supported": false]) }
      let s = WCSession.default
      result(["supported": true, "paired": s.isPaired, "installed": s.isWatchAppInstalled, "reachable": s.isReachable])
    case "send":
      guard WCSession.isSupported(), WCSession.default.activationState == .activated else {
        return result(FlutterError(code: "watch", message: "The Apple Watch link is not ready.", details: nil))
      }
      guard WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else {
        return result(FlutterError(code: "watch", message: "Install Tama on your Apple Watch first (Watch app on the iPhone → Available apps).", details: nil))
      }
      // the ROM (the saves go through CloudBridge)
      if let id = args["id"] as? String, let rev = args["rev"] as? String, let dump = args["dump"] as? String {
        let same = WCSession.default.outstandingFileTransfers.contains { $0.file.metadata?["id"] as? String == id && $0.file.metadata?["rev"] as? String == rev }
        if !same { WCSession.default.transferFile(URL(fileURLWithPath: dump), metadata: ["kind": "dump", "id": id, "rev": rev]) }
      }
      result(nil)
    case "call":
      // the pet calls: a live message when the watch app is reachable, else queued user info
      // (delivered when the watch can take it); the watch pops a notification with sound
      guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled else { return result(nil) }
      let info: [String: Any] = ["call": args["name"] as? String ?? "Tama", "why": args["why"] as? String ?? "Your Tamagotchi is calling you.",
                                 "at": Date().timeIntervalSince1970]
      if WCSession.default.isReachable {
        WCSession.default.sendMessage(info, replyHandler: nil) { _ in WCSession.default.transferUserInfo(info) }
      } else {
        WCSession.default.transferUserInfo(info)
      }
      result(nil)
    case "pending":
      // saves that came from the watch while the app was not listening
      let p = pending
      pending.removeAll()
      result(p)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { DispatchQueue.main.async { self.near?.begin() } }
  func sessionWatchStateDidChange(_ session: WCSession) { DispatchQueue.main.async { self.near?.begin() } }
  func sessionReachabilityDidChange(_ session: WCSession) {
    if session.isReachable { DispatchQueue.main.async { self.near?.begin() } }
  }
  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { came(message) }
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { came(userInfo) }

  private func came(_ m: [String: Any]) {
    if near?.heard(m) == true { return }
    // a game's ROM is missing on the watch
    if let id = m["want"] as? String { DispatchQueue.main.async { self.channel.invokeMethod("want", arguments: id) } }
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}
  func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }

  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    let m = file.metadata ?? [:]
    guard (m["kind"] as? String) == "save", let id = m["id"] as? String else { return }
    let dest = inbox.appendingPathComponent("\(id)-\(Int(Date().timeIntervalSince1970 * 1000)).save")
    do {
      try FileManager.default.moveItem(at: file.fileURL, to: dest)
    } catch {
      try? FileManager.default.copyItem(at: file.fileURL, to: dest)
    }
    let item: [String: Any] = ["id": id, "path": dest.path, "savedAt": m["savedAt"] ?? 0]
    DispatchQueue.main.async {
      self.channel.invokeMethod("save", arguments: item) { r in
        // nobody listening yet (the app is starting): kept for "pending"
        if r is FlutterError || (r as? NSObject) == FlutterMethodNotImplemented { self.pending.append(item) }
      }
    }
  }
}
