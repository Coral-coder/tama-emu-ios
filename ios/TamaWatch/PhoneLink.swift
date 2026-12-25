import Foundation
import UserNotifications
import WatchConnectivity
import WatchKit

/// The link with the phone: ROMs come in, and what each writes into iCloud the other hears at once.
final class PhoneLink: NSObject, WCSessionDelegate {
  static let shared = PhoneLink()

  func start() {
    guard WCSession.isSupported() else { return }
    near = NearLink(OneSeat.shared.box, to: "phone")
    WCSession.default.delegate = self
    WCSession.default.activate()
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  private var near: NearLink?
  private var wanted: String?

  /// A game's ROM is needed from the iPhone.
  func want(_ id: String) {
    wanted = id
    ask()
  }

  private func ask() {
    guard let id = wanted, WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
    wanted = nil
    let m = ["want": id]
    let queued = {
      for t in WCSession.default.outstandingUserInfoTransfers where t.userInfo["want"] as? String == id { t.cancel() }
      WCSession.default.transferUserInfo(m)
    }
    if WCSession.default.isReachable { WCSession.default.sendMessage(m, replyHandler: nil) { _ in queued() } } else { _ = queued() }
  }

  func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
    DispatchQueue.main.async {
      self.near?.begin()
      self.ask()
    }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    if session.isReachable { DispatchQueue.main.async { self.near?.begin() } }
  }

  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    WatchLibrary.shared.receive(file.fileURL, file.metadata ?? [:])
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    if near?.heard(message) != true { calling(message) }
  }

  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    if near?.heard(userInfo) != true { calling(userInfo) }
  }

  /// The pet calls (sent by the phone): a notification with sound, and a tap on the wrist.
  private func calling(_ info: [String: Any]) {
    guard let name = info["call"] as? String else { return }
    // an old call delivered late is not worth a buzz
    if let at = info["at"] as? Double, Date().timeIntervalSince1970 - at > 600 { return }
    DispatchQueue.main.async { WKInterfaceDevice.current().play(.notification) }
    let c = UNMutableNotificationContent()
    c.title = name
    c.body = info["why"] as? String ?? "Your Tamagotchi is calling you."
    c.sound = .default
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "call-\(Date().timeIntervalSince1970)", content: c, trigger: nil))
  }
}
