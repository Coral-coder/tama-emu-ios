import Foundation

/// What this TV keeps of the games: the ROM, the save the emulator works on, and their facts.
/// tvOS may clear an app's files whenever the app is not running: the save is in iCloud then, and
/// the ROM comes from the iPhone again.
final class TamaStore: SeatFiles {
  private let defaults: UserDefaults
  let root: URL
  /// The game whose ROM is needed from the iPhone.
  private(set) var wanted: String?
  var onWant: (() -> Void)?

  init(defaults: UserDefaults = .standard, root: URL? = nil) {
    self.defaults = defaults
    self.root = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("games", isDirectory: true)
    bringOver()
  }

  private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
  func dumpFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.bin") }
  func saveFile(_ id: String) -> URL { dir(id).appendingPathComponent("game.save") }
  private func revFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.rev") }

  // ---- games ----

  func games() -> [CloudTama.Record] {
    (defaults.stringArray(forKey: "games") ?? []).compactMap { id in
      defaults.data(forKey: "game." + id).flatMap { try? JSONDecoder().decode(CloudTama.Record.self, from: $0) }
    }
  }

  func remember(_ g: CloudTama.Record) {
    var g = g
    g.save = Data()
    guard let j = try? JSONEncoder().encode(g) else { return }
    defaults.set(j, forKey: "game." + g.id)
    let ids = defaults.stringArray(forKey: "games") ?? []
    if !ids.contains(g.id) { defaults.set(ids + [g.id], forKey: "games") }
  }

  func save(_ id: String) -> Data? {
    guard let f = try? Data(contentsOf: saveFile(id)), TvSave.whole(f) else { return nil }
    return f
  }

  func put(_ id: String, _ save: Data) { write(save, to: saveFile(id)) }

  // ---- ROMs ----

  func dump(_ id: String, _ rom: String) -> URL? { dumpRev(id) == rom ? dumpFile(id) : nil }

  func want(_ id: String?) {
    guard id != wanted else { return }
    wanted = id
    onWant?()
  }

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

  // ---- the key for the iPhone ----

  /// This TV on the home network: its name there and the key for the encrypted connection. The
  /// iPhone finds both in iCloud.
  func pairing() -> TvPairing {
    if let u = defaults.string(forKey: "pairing").flatMap({ URL(string: $0) }), let p = TvPairing(url: u) { return p }
    let p = TvPairing.fresh()
    defaults.set(p.url?.absoluteString, forKey: "pairing")
    return p
  }

  // ---- from the first version ----

  /// A Tama that was lent to this TV by the first version (TestFlight builds 76 to 78): its save,
  /// kept in the settings or its file, and its facts.
  private struct Stay: Codable {
    var id: String
    var name: String
    var key: UInt32
    var care: UInt32
    var rev: String
  }

  private struct Choice: Codable {
    var nanny: Bool
    var keep: UInt32
  }

  private func bringOver() {
    for id in defaults.stringArray(forKey: "stays") ?? [] {
      if let s = defaults.data(forKey: "stay." + id).flatMap({ try? JSONDecoder().decode(Stay.self, from: $0) }) {
        let c = defaults.data(forKey: "care." + id).flatMap { try? JSONDecoder().decode(Choice.self, from: $0) }
        remember(CloudTama.Record(id: id, name: s.name, key: s.key, keep: c?.keep ?? s.care, nanny: c?.nanny ?? false, careAt: c == nil ? 0 : 1,
                                  rom: s.rev, version: .init(), at: 0, save: Data()))
        if save(id) == nil, let d = defaults.data(forKey: "save." + id).flatMap(Packed.open), TvSave.whole(d) { put(id, d) }
      }
      for k in ["stay.", "save.", "care."] { defaults.removeObject(forKey: k + id) }
    }
    defaults.removeObject(forKey: "stays")
  }
}
