import Foundation

/// The user's iCloud key-value store: the same for the iPhone's, the Watch's and the Apple TV's
/// app (their entitlements name the same store). Works without internet too; what was written
/// goes out when there is some again.
final class SkyBox: CloudBox {
  private let store = NSUbiquitousKeyValueStore.default
  private var token: NSObjectProtocol?

  /// [changed]: something came in from another device (on the main queue).
  init(changed: @escaping () -> Void) {
    token = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main) { n in
      if (n.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int) == NSUbiquitousKeyValueStoreQuotaViolationChange { NSLog("SkyBox: iCloud's store is full") }
      changed()
    }
    store.synchronize()
  }

  deinit { if let t = token { NotificationCenter.default.removeObserver(t) } }

  func get(_ key: String) -> Data? { store.data(forKey: key) }

  func set(_ d: Data?, _ key: String) {
    if let d = d {
      store.set(d, forKey: key)
    } else {
      store.removeObject(forKey: key)
    }
  }

  func keys() -> [String] { Array(store.dictionaryRepresentation.keys) }
  func sync() { store.synchronize() }

  /// Somebody is signed in to iCloud on this device.
  static var signedIn: Bool {
    #if os(watchOS)
      return true
    #else
      return FileManager.default.ubiquityIdentityToken != nil
    #endif
  }
}

/// What a device keeps for itself.
final class HomeBox: CloudBox {
  private let defaults: UserDefaults
  init(_ d: UserDefaults = .standard) { defaults = d }
  func get(_ key: String) -> Data? { defaults.data(forKey: "one." + key) }
  func set(_ d: Data?, _ key: String) { defaults.set(d, forKey: "one." + key) }
  func keys() -> [String] { [] }
  func sync() {}

  /// This device's own name in iCloud, made once.
  var me: String {
    if let m = defaults.string(forKey: "one.me") { return m }
    let m = (0..<6).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    defaults.set(m, forKey: "one.me")
    return m
  }
}

#if DEBUG
  /// A folder in iCloud's place, for the checks: another program plays the other devices in it.
  final class FolderBox: CloudBox {
    private let dir: URL
    private var seen = ""
    private var timer: Timer?

    init(_ path: String, changed: @escaping () -> Void) {
      dir = URL(fileURLWithPath: path, isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      seen = state()
      timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
        guard let self = self else { return }
        let s = self.state()
        if s != self.seen {
          self.seen = s
          changed()
        }
      }
    }

    private func state() -> String {
      keys().sorted().map { k in "\(k) \((try? FileManager.default.attributesOfItem(atPath: file(k).path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)" }.joined(separator: "|")
    }

    private func file(_ key: String) -> URL { dir.appendingPathComponent(key.replacingOccurrences(of: "/", with: "~")) }
    func get(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }
    func set(_ d: Data?, _ key: String) {
      if let d = d { try? d.write(to: file(key), options: .atomic) } else { try? FileManager.default.removeItem(at: file(key)) }
    }
    func keys() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.map { $0.replacingOccurrences(of: "~", with: "/") } }
    func sync() {}
  }
#endif
