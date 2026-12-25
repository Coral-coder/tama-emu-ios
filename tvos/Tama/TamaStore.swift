import Foundation

/// A Tama staying on this TV: which game, under which lease, and how far its saves got.
struct Stay: Codable, Equatable {
  var id: String
  var name: String
  var lease: String
  var key: UInt32
  var care: UInt32
  /// The ROM it runs on (see [TamaStore.dumpRev]).
  var rev: String
  /// The number of the newest save, and of the newest one the iPhone confirmed.
  var n = 0
  var sent = 0
  /// Left: only its way back to the iPhone is still open.
  var ended = false
  /// Its last save was sent to the iPhone, which may have it although no answer came.
  var flying = false
}

/// What this TV keeps. tvOS may clear an app's files whenever the app is not running; only the
/// app's settings (up to 500 KB) are safe from that. So a Tama that stays here has its save in the
/// settings, and the files (the ROM, the save the emulator works on) can be had again.
final class TamaStore {
  private let defaults: UserDefaults
  let root: URL
  static let room = 400 * 1024

  init(defaults: UserDefaults = .standard, root: URL? = nil) {
    self.defaults = defaults
    self.root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("games", isDirectory: true)
  }

  private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
  func dumpFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.bin") }
  func saveFile(_ id: String) -> URL { dir(id).appendingPathComponent("game.save") }
  private func revFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.rev") }

  // ---- stays ----

  func stays() -> [Stay] {
    let ids = defaults.stringArray(forKey: "stays") ?? []
    return ids.compactMap { stay($0) }
  }

  func stay(_ id: String) -> Stay? {
    defaults.data(forKey: "stay." + id).flatMap { try? JSONDecoder().decode(Stay.self, from: $0) }
  }

  /// Remembers the stay, with its save when there is a new one. [file]: also puts it where the
  /// emulator reads it (never while it runs: the file is its own then, and may be newer already).
  func put(_ s: Stay, save: Data? = nil, file: Bool = false) {
    if let d = save {
      if file { write(d, to: saveFile(s.id)) }
      let packed = TamaStore.pack(d)
      let others = (defaults.stringArray(forKey: "stays") ?? []).filter { $0 != s.id }.reduce(0) { $0 + (defaults.data(forKey: "save." + $1)?.count ?? 0) }
      // past the room there is, the settings would take the whole app down: the file alone then
      if packed.count + others <= TamaStore.room {
        defaults.set(packed, forKey: "save." + s.id)
      } else {
        defaults.removeObject(forKey: "save." + s.id)
      }
    }
    if let j = try? JSONEncoder().encode(s) { defaults.set(j, forKey: "stay." + s.id) }
    var ids = defaults.stringArray(forKey: "stays") ?? []
    if !ids.contains(s.id) {
      ids.append(s.id)
      defaults.set(ids, forKey: "stays")
    }
    defaults.synchronize()
  }

  /// The newest complete save of a stay: the file the emulator writes, or, when that was cleared,
  /// the one in the settings.
  func save(_ id: String) -> Data? {
    if let f = try? Data(contentsOf: saveFile(id)), TvSave.whole(f) { return f }
    return defaults.data(forKey: "save." + id).flatMap(TamaStore.unpack).flatMap { TvSave.whole($0) ? $0 : nil }
  }

  /// The Tama is back on the iPhone.
  func end(_ id: String) {
    defaults.removeObject(forKey: "stay." + id)
    defaults.removeObject(forKey: "save." + id)
    defaults.set((defaults.stringArray(forKey: "stays") ?? []).filter { $0 != id }, forKey: "stays")
    defaults.synchronize()
    try? FileManager.default.removeItem(at: saveFile(id))
  }

  // ---- how it is looked after ----

  /// The choices made here for this game; the iPhone's ([phone]) until there are any, and again
  /// once it chose anew.
  func care(_ id: String, phone: UInt32) -> CareChoice {
    let c = defaults.data(forKey: "care." + id).flatMap { try? JSONDecoder().decode(CareChoice.self, from: $0) }
    if let c = c, c.phone == phone { return c }
    return CareChoice(nanny: c?.nanny ?? false, keep: phone, phone: phone)
  }

  func setCare(_ id: String, _ c: CareChoice) {
    if let j = try? JSONEncoder().encode(c) { defaults.set(j, forKey: "care." + id) }
  }

  // ---- ROMs ----

  /// Which ROM of this game is here, nil when there is none (or its file was cleared).
  func dumpRev(_ id: String) -> String? {
    guard FileManager.default.fileExists(atPath: dumpFile(id).path) else { return nil }
    return try? String(contentsOf: revFile(id), encoding: .utf8)
  }

  func putDump(_ id: String, rev: String, _ d: Data) -> Bool {
    try? FileManager.default.removeItem(at: revFile(id))
    return write(d, to: dumpFile(id)) && write(Data(rev.utf8), to: revFile(id))
  }

  func dropDump(_ id: String) {
    try? FileManager.default.removeItem(at: revFile(id))
    try? FileManager.default.removeItem(at: dumpFile(id))
  }

  @discardableResult
  private func write(_ d: Data, to: URL) -> Bool {
    do {
      try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
      try d.write(to: to, options: .atomic)
      return true
    } catch {
      return false
    }
  }

  // ---- the iPhone this TV belongs to ----

  func pairing() -> TvPairing {
    if let u = defaults.string(forKey: "pairing").flatMap({ URL(string: $0) }), let p = TvPairing(url: u) { return p }
    let p = TvPairing.fresh()
    defaults.set(p.url?.absoluteString, forKey: "pairing")
    defaults.synchronize()
    return p
  }

  // ---- packing ----

  private static func pack(_ d: Data) -> Data {
    #if canImport(Darwin)
      if let c = try? (d as NSData).compressed(using: .lzfse) { return Data([1]) + (c as Data) }
    #endif
    return Data([0]) + d
  }

  private static func unpack(_ d: Data) -> Data? {
    guard let how = d.first else { return nil }
    let b = Data(d.dropFirst())
    if how == 0 { return b }
    #if canImport(Darwin)
      return (try? (b as NSData).decompressed(using: .lzfse)) as Data?
    #else
      return nil
    #endif
  }
}
