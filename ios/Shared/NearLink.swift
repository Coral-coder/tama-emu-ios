import Foundation
import WatchConnectivity

/// iPhone and Apple Watch telling each other at once what they write into iCloud (RelayBox).
/// While both apps run it goes straight across; else it waits for the other app, the newest of
/// each kind, sent off when a game changes hands. Everything on the main queue.
final class NearLink {
  private let box: RelayBox
  private let other: String
  private var waiting: [String: Data] = [:]

  init(_ box: RelayBox, to other: String) {
    self.box = box
    self.other = other
  }

  /// The way is there, or the other app was just opened: it hears all there is.
  func begin() {
    guard ready else { return }
    box.link(other) { [weak self] k, v in self?.tell(k, v) }
  }

  private var ready: Bool {
    let s = WCSession.default
    guard WCSession.isSupported(), s.activationState == .activated else { return false }
    #if os(iOS)
      return s.isPaired && s.isWatchAppInstalled
    #else
      return true
    #endif
  }

  private func tell(_ k: String, _ v: Data) {
    guard ready else { return }
    // (a message takes 65 KB at most)
    guard WCSession.default.isReachable, v.count < 60_000 else { return wait(k, v) }
    waiting[k] = nil
    WCSession.default.sendMessage(["k": k, "v": v], replyHandler: nil) { [weak self] _ in
      DispatchQueue.main.async { self?.wait(k, v) }
    }
  }

  private func wait(_ k: String, _ v: Data) {
    waiting[k] = v
    if k.hasPrefix("has/") { flush() }
  }

  /// The saves first, then who has the game.
  private func flush() {
    guard ready else { return }
    for (k, v) in waiting.sorted(by: { $0.key > $1.key }) {
      for t in WCSession.default.outstandingUserInfoTransfers where t.userInfo["k"] as? String == k { t.cancel() }
      WCSession.default.transferUserInfo(["k": k, "v": v])
    }
    waiting = [:]
  }

  /// What came over; false: something else.
  func heard(_ m: [String: Any]) -> Bool {
    guard let k = m["k"] as? String, let v = m["v"] as? Data else { return false }
    DispatchQueue.main.async { self.box.hear(k, v, from: self.other) }
    return true
  }
}
