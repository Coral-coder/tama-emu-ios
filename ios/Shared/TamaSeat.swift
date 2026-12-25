import Foundation

/// The emulator, as the seat sees it.
protocol SeatPlayer: AnyObject {
  /// Runs the game on this ROM and save. Returns why it does not, nil when it runs.
  func start(_ g: CloudTama.Record, dump: URL, save: URL) -> String?
  /// Stops it; its save is in the save file then.
  func stop()
}

/// The device's files, as the seat sees them.
protocol SeatFiles: AnyObject {
  /// The games known here without iCloud (their facts; the save is not in there).
  func games() -> [CloudTama.Record]
  func remember(_ g: CloudTama.Record)
  func save(_ id: String) -> Data?
  func put(_ id: String, _ save: Data)
  func saveFile(_ id: String) -> URL
  /// The ROM, when it is here in this version.
  func dump(_ id: String, _ rom: String) -> URL?
  /// It is needed from the iPhone (nil: not any more).
  func want(_ id: String?)
}

/// A place to play the one Tama (Apple TV and Apple Watch): opens a game on its newest save, takes
/// it over from the device it was on, sends every save, and gives it up when another device opens
/// it. See CloudTama. Everything happens on the main queue.
final class TamaSeat {
  enum Stage: Equatable {
    /// Nothing is known yet: iCloud has not said anything.
    case empty
    case games
    /// Its name, and the device it comes from.
    case coming(String, String)
    /// The ROM is needed once from the iPhone; the game's name.
    case rom(String)
    case playing(String)
  }

  let cloud: CloudTama
  private weak var player: SeatPlayer?
  private let files: SeatFiles
  private let now: () -> Double
  private let later: (Double, @escaping () -> Void) -> Void
  /// Goes on by itself when the app is opened although another device has the game on its screen.
  private let bold: Bool
  var onChange: (() -> Void)?

  private(set) var stage: Stage = .empty { didSet { if stage != oldValue { onChange?() } } }
  private(set) var note: String? { didSet { if note != oldValue { onChange?() } } }
  /// The game that is wanted or played.
  private(set) var game: String?
  private var waiting: CloudTama.Before?
  private var turn = 0
  private var since = 0.0
  private var fresh = false // opened, and no game was chosen yet
  private var last: String?

  static let patience = 10.0

  init(cloud: CloudTama, player: SeatPlayer, files: SeatFiles, bold: Bool, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
       later: @escaping (Double, @escaping () -> Void) -> Void = { s, f in DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }) {
    self.cloud = cloud
    self.player = player
    self.files = files
    self.bold = bold
    self.now = now
    self.later = later
    cloud.putAside = { [weak cloud] in cloud?.leaveAside($0, $1, $2) }
  }

  /// The games to choose from, by name.
  var list: [CloudTama.Record] {
    var g = cloud.games()
    for l in files.games() where !g.contains(where: { $0.id == l.id }) && files.save(l.id) != nil { g.append(l) }
    return g.sorted { $0.name < $1.name }
  }

  private var playing: String? { if case .playing(let id) = stage { return id } else { return nil } }

  private func rest() {
    game = nil
    waiting = nil
    turn += 1
    files.want(nil)
    let l = list
    stage = l.isEmpty ? .empty : .games
    onChange?()
  }

  // ---- the app ----

  /// The app is on screen: the Tama goes on here, the one played last anywhere.
  func appear() {
    fresh = true
    cloud.look()
    goOn()
  }

  private func goOn() {
    guard fresh, game == nil else { return }
    let l = list
    let newest = l.max { $0.at < $1.at }?.id
    guard let id = newest ?? last else { return rest() }
    fresh = false
    if !bold, let h = cloud.holder(id), h.device != cloud.me, h.on == .onScreen {
      note = "\(l.first { $0.id == id }?.name ?? "Your Tama") is on your \(h.name) now."
      return rest()
    }
    open(id)
  }

  /// The app is left, or the device goes to sleep.
  func disappear() {
    fresh = false
    if let id = game {
      last = id
      close()
    }
    note = nil
    rest()
  }

  // ---- a game ----

  func open(_ id: String) {
    if game == id { return }
    if game != nil { close() }
    fresh = false
    note = nil
    game = id
    turn += 1
    // without its ROM nothing can be played here yet: the game stays where it is until it came
    if let g = list.first(where: { $0.id == id }), files.dump(id, g.rom) == nil { return need(g) }
    files.want(nil)
    if let b = cloud.claim(id) {
      waiting = b
      stage = .coming(name(id), b.name)
      let mine = turn
      later(TamaSeat.patience) { [weak self] in
        guard let self = self, self.turn == mine, let b = self.waiting else { return }
        self.cloud.gaveUp(id, on: b)
        self.waiting = nil
        self.begin(id)
      }
    } else {
      begin(id)
    }
  }

  private func name(_ id: String) -> String { list.first { $0.id == id }?.name ?? id }

  private func begin(_ id: String) {
    guard game == id else { return }
    if let r = cloud.newer(id, here: files.save(id)), let d = Packed.open(r.save) { files.put(id, d) }
    guard var g = cloud.games().first(where: { $0.id == id }) ?? files.games().first(where: { $0.id == id }), let d = files.save(id) else {
      cloud.place(id, .left)
      note = "This Tama is not here yet. Open Tama on your iPhone."
      return rest()
    }
    if let c = cloud.care(id) { (g.keep, g.nanny, g.careAt) = c }
    g.save = Data()
    files.remember(g)
    guard let dump = files.dump(id, g.rom) else {
      cloud.place(id, .left)
      return need(g)
    }
    if let why = player?.start(g, dump: dump, save: files.saveFile(id)) {
      cloud.place(id, .left)
      note = why
      return rest()
    }
    since = now()
    cloud.tell(d, g)
    note = nil
    stage = .playing(id)
  }

  private func need(_ g: CloudTama.Record) {
    stage = .rom(g.name)
    files.want(g.id)
  }

  /// The ROM arrived: now the game comes here.
  func romCame(_ id: String) {
    guard game == id, case .rom = stage else { return }
    game = nil
    open(id)
  }

  /// Back to the list.
  func leave() {
    if game != nil { close() }
    rest()
  }

  /// Stops: the last save goes out, and the game is free for others.
  private func close() {
    guard let id = game else { return }
    if case .rom = stage { return }
    if playing != nil {
      player?.stop()
      saved()
    }
    cloud.place(id, .left)
  }

  /// The game wrote its save.
  func saved() {
    guard let id = playing, let g = files.games().first(where: { $0.id == id }), let d = files.save(id) else { return }
    let t = now()
    cloud.saved(d, g, played: t - since)
    since = t
  }

  /// The device slept over the running game: that time was not played.
  func rested() { since = now() }

  /// The emulator stopped by itself.
  func broke(_ why: String) {
    guard playing != nil else { return }
    close()
    note = why
    rest()
  }

  /// What was wanted cannot be done.
  func fail(_ why: String) {
    if game != nil { close() }
    note = why
    rest()
  }

  /// Another way of looking after it was chosen here.
  func choose(keep: UInt32, nanny: Bool) {
    guard let id = playing, var g = files.games().first(where: { $0.id == id }), let d = files.save(id) else { return }
    (g.keep, g.nanny, g.careAt) = (keep, nanny, Date().timeIntervalSince1970)
    files.remember(g)
    cloud.tell(d, g)
  }

  // ---- iCloud ----

  /// Something of another device came in.
  func changed() {
    guard let id = game else {
      if stage == .empty || stage == .games {
        goOn()
        if game == nil { rest() }
      }
      return
    }
    if case .rom = stage { return } // not here yet, wherever it is meanwhile
    if let by = cloud.taken(id) {
      let n = name(id)
      close()
      note = "\(n) is on your \(by) now."
      return rest()
    }
    if let b = waiting {
      if !cloud.waits(id, for: b) {
        waiting = nil
        begin(id)
      }
      return
    }
    guard playing != nil else { return }
    // the device it came from sent its last save late, or was without internet
    if cloud.brings(id, here: files.save(id)) {
      player?.stop()
      saved()
      begin(id)
    }
  }
}
