import Foundation

/// What the Watch keeps of the games: Documents/games/<id>/{dump.bin, dump.rev, game.save, meta.json}.
/// The ROM comes from the iPhone, once; the saves through iCloud and from the iPhone (OneSeat).
final class WatchLibrary: SeatFiles {
  static let shared = WatchLibrary()

  /// A game's facts. (savedAt and care: as the first versions wrote them.)
  private struct Meta: Codable {
    var id: String
    var name: String
    var key: UInt32
    var savedAt = 0.0
    var care: UInt32?
    var nanny: Bool?
    var careAt: Double?
    var rom: String?
  }

  private let root: URL = {
    let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("games", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }()

  private func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
  private func dumpFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.bin") }
  private func revFile(_ id: String) -> URL { dir(id).appendingPathComponent("dump.rev") }
  private func metaFile(_ id: String) -> URL { dir(id).appendingPathComponent("meta.json") }
  func saveFile(_ id: String) -> URL { dir(id).appendingPathComponent("game.save") }

  func games() -> [CloudTama.Record] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { id in
      guard let d = try? Data(contentsOf: metaFile(id)), let m = try? JSONDecoder().decode(Meta.self, from: d) else { return nil }
      return CloudTama.Record(id: m.id, name: m.name.replacingOccurrences(of: "Tamagotchi Paradise · ", with: ""), key: m.key, keep: m.care ?? 0, nanny: m.nanny ?? false,
                              careAt: m.careAt ?? 0, rom: m.rom ?? rev(id) ?? "", version: .init(), at: m.savedAt, save: Data())
    }
  }

  func remember(_ g: CloudTama.Record) {
    guard let d = try? JSONEncoder().encode(Meta(id: g.id, name: g.name, key: g.key, savedAt: g.at, care: g.keep, nanny: g.nanny, careAt: g.careAt, rom: g.rom)) else { return }
    try? FileManager.default.createDirectory(at: dir(g.id), withIntermediateDirectories: true)
    try? d.write(to: metaFile(g.id), options: .atomic)
  }

  func save(_ id: String) -> Data? {
    guard let d = try? Data(contentsOf: saveFile(id)), TvSave.whole(d) else { return nil }
    return d
  }

  func put(_ id: String, _ save: Data) {
    try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
    try? save.write(to: saveFile(id), options: .atomic)
  }

  // ---- ROMs ----

  private func rev(_ id: String) -> String? { try? String(contentsOf: revFile(id), encoding: .utf8) }

  /// (A ROM from before they were told apart is taken for the right one.)
  func dump(_ id: String, _ rom: String) -> URL? {
    guard FileManager.default.fileExists(atPath: dumpFile(id).path), rev(id) ?? rom == rom else { return nil }
    return dumpFile(id)
  }

  func want(_ id: String?) { if let id = id { PhoneLink.shared.want(id) } }

  /// Puts a received ROM in place (WatchConnectivity deletes its own copy as soon as this returns).
  func receive(_ file: URL, _ m: [String: Any]) {
    guard m["kind"] as? String == "dump", let id = m["id"] as? String else { return }
    try? FileManager.default.createDirectory(at: dir(id), withIntermediateDirectories: true)
    let new = dir(id).appendingPathComponent("dump.new")
    try? FileManager.default.removeItem(at: new)
    do {
      try FileManager.default.moveItem(at: file, to: new)
      try? FileManager.default.removeItem(at: revFile(id))
      // (a running game has read its ROM whole)
      try? FileManager.default.removeItem(at: dumpFile(id))
      try FileManager.default.moveItem(at: new, to: dumpFile(id))
      if let r = m["rev"] as? String { try Data(r.utf8).write(to: revFile(id), options: .atomic) }
    } catch {
      NSLog("WatchLibrary: \(error)")
      return
    }
    DispatchQueue.main.async { OneSeat.shared.romCame(id) }
  }
}
