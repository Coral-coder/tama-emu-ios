import Foundation

/// Where the devices leave word for each other: the user's iCloud key-value store (or a test's).
/// Every device writes keys of its own only, so no write of one can take away another's.
protocol CloudBox: AnyObject {
  func get(_ key: String) -> Data?
  func set(_ d: Data?, _ key: String)
  func keys() -> [String]
  /// Sends what is new and looks for what others sent.
  func sync()
}

/// One Tama on every device: iPhone, Apple Watch and Apple TV (compiled into all three).
///
/// Each device leaves its newest save of a game in iCloud, with what it is made from: how many
/// saves of each device are in it. So it is always known whether one save goes on from another or
/// the two went apart. A save that goes on from the one here is taken over; an older one never
/// is. Two that went apart (both played without internet) are settled the same way on every
/// device: the one that was played longer goes on, the other is kept as a backup.
///
/// The Tama is played in one place: a device that opens it says so, and the one that had it writes
/// its save, sends it and stops.
final class CloudTama {
  struct Version: Codable, Equatable {
    /// How many saves of each device are in this one.
    var saves: [String: Int] = [:]
    /// Seconds this Tama was played since iCloud knows it.
    var played = 0.0

    func holds(_ o: Version) -> Bool { o.saves.allSatisfy { (saves[$0.key] ?? 0) >= $0.value } }

    func with(_ o: Version) -> Version {
      var v = self
      v.saves.merge(o.saves) { max($0, $1) }
      return v
    }
  }

  /// A game's save as a device left it.
  struct Record: Codable, Equatable {
    var id: String
    var name: String
    var key: UInt32
    var keep: UInt32 // the care kept up by itself
    var nanny: Bool
    /// Which ROM it runs on.
    var rom: String
    var version: Version
    var at: Double // when it was written, seconds since 1970
    var save: Data // packed
  }

  /// Who has a game: the device that opened it last (the highest turn).
  struct Claim: Codable, Equatable {
    var id: String
    var turn: Int
    var device: String // its name for people: "iPhone"
    /// It is being played there now (false: it was left, and its last save is in iCloud).
    var on: Bool
  }

  /// What this device remembers of a game besides its save.
  struct Mine: Codable, Equatable {
    var version = Version()
    /// The save it speaks of: one that was changed here since (played, restored, edited) is new.
    var print: UInt64 = 0
    /// Saves that were put aside already.
    var aside: [Version] = []
  }

  private static func print(_ d: Data) -> UInt64 { d.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }

  let me: String
  private let name: String
  private let box: CloudBox
  private let memory: CloudBox // stays on this device
  /// Keeps a save that lost against another one: (game, save, name of the game).
  var putAside: ((String, Data, String) -> Void)?

  init(me: String, name: String, box: CloudBox, memory: CloudBox) {
    self.me = me
    self.name = name
    self.box = box
    self.memory = memory
  }

  // ---- what is in iCloud ----

  private static func decode<T: Decodable>(_ d: Data?) -> T? { d.flatMap { try? JSONDecoder().decode(T.self, from: $0) } }

  /// Every device's record of a game (or of all), whole ones only.
  private func records(_ id: String? = nil) -> [(device: String, record: Record)] {
    box.keys().compactMap { k in
      guard k.hasPrefix("save/"), id == nil || k.hasSuffix("/" + id!), let r: Record = CloudTama.decode(box.get(k)),
            id == nil || r.id == id, let d = Packed.open(r.save), TvSave.whole(d) else { return nil }
      return (String(k.dropFirst(5).prefix { $0 != "/" }), r)
    }
  }

  private func claims(_ id: String) -> [(device: String, claim: Claim)] {
    box.keys().compactMap { k in
      guard k.hasPrefix("has/"), k.hasSuffix("/" + id), let c: Claim = CloudTama.decode(box.get(k)), c.id == id else { return nil }
      return (String(k.dropFirst(4).prefix { $0 != "/" }), c)
    }
  }

  /// The device that has the game: its key, its name, and whether it is being played there.
  func holder(_ id: String) -> (device: String, name: String, on: Bool)? {
    claims(id).max { ($0.claim.turn, $0.device) < ($1.claim.turn, $1.device) }.map { ($0.device, $0.claim.device, $0.claim.on) }
  }

  /// The games in iCloud, each with the facts of the save that counts.
  func games() -> [Record] {
    Dictionary(grouping: records().map(\.record), by: \.id).values.compactMap { CloudTama.best($0) }.sorted { $0.name < $1.name }
  }

  /// The same choice on every device: a save that holds all the others, or, when they went apart,
  /// the one played longest (then the newest, then any fixed order).
  private static func best(_ all: [Record]) -> Record? {
    let top = all.filter { r in !all.contains { $0.version != r.version && $0.version.holds(r.version) && !r.version.holds($0.version) } }
    return top.max { a, b in
      if a.version.played != b.version.played { return a.version.played < b.version.played }
      if a.at != b.at { return a.at < b.at }
      return a.save.lexicographicallyPrecedes(b.save)
    }
  }

  // ---- this device ----

  func mine(_ id: String) -> Mine { CloudTama.decode(memory.get("mine/" + id)) ?? Mine() }
  private func setMine(_ id: String, _ m: Mine) { memory.set(try? JSONEncoder().encode(m), "mine/" + id) }

  /// Says that the game is played here from now on.
  func claim(_ id: String) {
    let turn = (claims(id).map(\.claim.turn).max() ?? 0) + 1
    box.set(try? JSONEncoder().encode(Claim(id: id, turn: turn, device: name, on: true)), "has/\(me)/\(id)")
    box.sync()
  }

  /// Left here: whoever opens it next need not wait.
  func release(_ id: String) {
    guard var c = claims(id).first(where: { $0.device == me })?.claim, c.on else { return }
    c.on = false
    box.set(try? JSONEncoder().encode(c), "has/\(me)/\(id)")
    box.sync()
  }

  /// Another device opened the game after this one: its name.
  func taken(_ id: String) -> String? { holder(id).flatMap { $0.device == me ? nil : $0.name } }

  /// A save written here: it goes on from what is here and is sent. [facts]: the game's name, key,
  /// care and ROM.
  func saved(_ save: Data, _ facts: Record, played: Double) {
    guard TvSave.whole(save) else { return }
    var m = mine(facts.id)
    m.print = CloudTama.print(save)
    m.version.saves[me, default: 0] += 1
    m.version.played += max(0, played)
    setMine(facts.id, m)
    send(save, facts, m.version)
  }

  /// The save as it is here, with its facts: sent when the game is opened (so the others know of
  /// it) and when only its care changed.
  func tell(_ save: Data, _ facts: Record) {
    guard TvSave.whole(save) else { return }
    send(save, facts, known(facts.id, save).version)
  }

  /// What this device remembers of the save it has; one it does not know yet (the first time with
  /// iCloud), or that was changed since, is new.
  private func known(_ id: String, _ save: Data) -> Mine {
    var m = mine(id)
    let p = CloudTama.print(save)
    if m.print != p {
      m.version.saves[me, default: 0] += 1
      m.print = p
      setMine(id, m)
    }
    return m
  }

  private func send(_ save: Data, _ facts: Record, _ v: Version) {
    var r = facts
    r.version = v
    r.at = Double(TvSave.time(save))
    r.save = Packed.make(save)
    guard let d = try? JSONEncoder().encode(r), d.count < CloudTama.most else { return }
    box.set(d, "save/\(me)/\(facts.id)")
  }
  /// The most one save may weigh in the store (1 MB for everything).
  static let most = 180 * 1024

  /// The save to go on from here, given the one that is here (nil: none): another device's when
  /// that one goes on from it, or was played longer after the two went apart. nil: the one here
  /// stays. What loses is put aside, never dropped.
  func newer(_ id: String, here: Data?) -> Record? {
    let whole = here.flatMap { TvSave.whole($0) ? $0 : nil }
    // this device's own word counts only when its save was cleared (tvOS does that)
    var all = records(id).filter { $0.device != me || whole == nil }.map(\.record)
    guard let sample = all.first else { return nil }
    var own: Record?
    var m = whole.map { known(id, $0) } ?? mine(id)
    if let h = whole {
      var r = sample
      r.version = m.version
      r.at = Double(TvSave.time(h))
      r.save = Packed.make(h)
      own = r
      all.append(r)
    }
    guard let win = CloudTama.best(all) else { return nil }
    // what went apart from the winner
    var after = win.version
    for r in all where !win.version.holds(r.version) {
      after = after.with(r.version)
      if !m.aside.contains(r.version), let d = Packed.open(r.save), d != Packed.open(win.save) {
        putAside?(id, d, r.name)
        m.aside = m.aside.suffix(31) + [r.version]
      }
    }
    if let o = own, o == win || o.version.holds(win.version) {
      m.version = after
      setMine(id, m)
      return nil
    }
    m.version = after
    m.print = Packed.open(win.save).map(CloudTama.print) ?? 0
    setMine(id, m)
    return win
  }
}

/// Bytes packed for the way.
enum Packed {
  static func make(_ d: Data) -> Data {
    #if canImport(Darwin)
      if let c = try? (d as NSData).compressed(using: .lzfse), c.length < d.count { return Data([1]) + (c as Data) }
    #endif
    return Data([0]) + d
  }

  static func open(_ d: Data) -> Data? {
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
