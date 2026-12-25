import Foundation

/// iCloud's store, and the quick ways beside it: what a device writes there it also tells a device
/// that is near (iPhone and Watch over their own link, iPhone and Apple TV over the home network),
/// which has it at once instead of when iCloud gets round to it. Every value carries the time of
/// its writing, so whichever way it came, the last one written counts; what comes in one way is
/// passed on the others.
final class RelayBox: CloudBox {
  private let sky: CloudBox
  private let home: CloudBox // what was heard stays here
  private var heard: [String: Data] = [:]
  private var last: UInt64 = 0
  private let clock: () -> Double
  private var links: [String: (String, Data) -> Void] = [:]
  /// Something new was heard over a link.
  var onNews: (() -> Void)?

  init(sky: CloudBox, home: CloudBox, clock: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
    self.sky = sky
    self.home = home
    self.clock = clock
    if let d = home.get("heard"), let h = try? JSONDecoder().decode([String: Data].self, from: d) { heard = h }
  }

  private static func time(_ d: Data) -> UInt64 { d.count < 8 ? 0 : d.prefix(8).reduce(0) { $0 << 8 | UInt64($1) } }

  /// The value with its time, the last written one.
  private func value(_ key: String) -> Data? {
    let a = sky.get(key).flatMap { $0.count > 8 ? $0 : nil }, b = heard[key]
    guard let x = a, let y = b else { return a ?? b }
    return RelayBox.time(y) > RelayBox.time(x) ? y : x
  }

  func get(_ key: String) -> Data? { value(key).map { Data($0.dropFirst(8)) } }

  func set(_ d: Data?, _ key: String) {
    if heard.removeValue(forKey: key) != nil { keep() }
    guard let d = d else { return sky.set(nil, key) }
    last = max(last + 1, UInt64(clock() * 1000), value(key).map { RelayBox.time($0) + 1 } ?? 0)
    let v = Data((0..<8).map { UInt8(truncatingIfNeeded: last >> (56 - 8 * $0)) }) + d
    sky.set(v, key)
    for l in links.values { l(key, v) }
  }

  func keys() -> [String] { Array(Set(sky.keys()).union(heard.keys)) }
  func sync() { sky.sync() }

  private func keep() { home.set(try? JSONEncoder().encode(heard), "heard") }

  /// A device came near: it is told all there is, and everything from now on. nil: it is gone.
  func link(_ name: String, _ tell: ((String, Data) -> Void)?) {
    links[name] = tell
    guard let t = tell else { return }
    for k in keys() where RelayBox.told(k) { if let v = value(k) { t(k, v) } }
  }

  private static func told(_ k: String) -> Bool { k.hasPrefix("save/") || k.hasPrefix("has/") }

  /// A device near told this.
  func hear(_ key: String, _ v: Data, from name: String) {
    guard RelayBox.told(key), v.count > 8, RelayBox.time(v) > value(key).map(RelayBox.time) ?? 0 else { return }
    heard[key] = v
    // what iCloud has by now need not be kept here too
    for k in heard.keys where k != key { if let s = sky.get(k), RelayBox.time(s) >= RelayBox.time(heard[k]!) { heard[k] = nil } }
    keep()
    for (n, l) in links where n != name { l(key, v) }
    onNews?()
  }
}
