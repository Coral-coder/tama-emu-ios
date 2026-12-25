import Foundation

/// The emulator, as the session sees it.
protocol TamaPlayer: AnyObject {
  /// Runs the game on this ROM and save. Returns why it does not, nil when it runs.
  func start(_ s: Stay, dump: URL, save: URL) -> String?
  /// Stops it; its save is in the save file then.
  func stop()
}

/// What this TV is doing: waiting for the iPhone, showing its games, playing one. The Tama is in
/// one place at a time (see ios/Shared/TvWire.swift): this side takes it, plays it, sends every
/// save the game writes, and gives it back when it is left. Until the iPhone confirmed the last
/// save, it stays remembered here.
///
/// Everything happens on the main queue.
final class TamaSession {
  struct Game: Equatable {
    let id: String
    let name: String
  }

  enum Stage: Equatable {
    /// No iPhone yet, and no Tama here.
    case waiting
    case games
    /// The Tama (by name) is on its way.
    case fetching(String)
    case playing(String)
  }

  private let store: TamaStore
  private weak var player: TamaPlayer?
  /// Tells the screens that something changed.
  var onChange: (() -> Void)?

  private(set) var stage: Stage = .waiting { didSet { if stage != oldValue { onChange?() } } }
  /// Something to tell on the next screen (an error, "it is on your iPhone now").
  private(set) var note: String? { didSet { if note != oldValue { onChange?() } } }
  private var phoneGames: [Game] = []
  private var sendToPhone: ((TvMessage) -> Void)?
  var connected: Bool { sendToPhone != nil }

  /// The game wanted now: asked of the iPhone, or waiting for its ROM or for the last stay's end.
  private var wanted: String?
  /// The game to open by itself when the iPhone is there: the one that was on when the app was
  /// left, else (once) the one played last on the iPhone.
  private var next: String?
  private var greeted = false
  private var asked = 0
  private var whenReturned: (() -> Void)?

  init(store: TamaStore, player: TamaPlayer) {
    self.store = store
    self.player = player
  }

  /// The games to choose from: the iPhone's, and a Tama still here.
  var games: [Game] {
    var g = connected ? phoneGames : []
    for s in store.stays() where !g.contains(where: { $0.id == s.id }) { g.append(Game(id: s.id, name: s.name)) }
    return g.sorted { $0.name < $1.name }
  }

  private var playing: String? {
    if case .playing(let id) = stage { return id }
    return nil
  }

  private func idle() {
    wanted = nil
    stage = games.isEmpty ? .waiting : .games
    onChange?()
  }

  // ---- the app ----

  /// The app came up. A Tama that is still here goes on at once, with or without the iPhone; one
  /// whose last save may have reached the iPhone waits for it (or for a press in the list).
  func open() {
    if let s = store.stays().first(where: { !$0.ended }) ?? next.flatMap({ store.stay($0) }), !s.flying {
      next = nil
      resume(s)
    } else if playing == nil {
      idle()
    }
  }

  /// The app is left (or the TV goes to sleep): the Tama goes home. [done] once it is there, or
  /// when the iPhone cannot be reached (it then stays remembered here).
  func close(done: @escaping () -> Void) {
    if let id = playing {
      next = id
      whenReturned = done
      finish(id)
      if store.stay(id) == nil || !connected { returned() }
    } else {
      if wanted != nil { next = wanted }
      abandon()
      done()
    }
    note = nil
    idle()
  }

  private func returned() {
    let d = whenReturned
    whenReturned = nil
    d?()
  }

  /// Chosen from the list.
  func play(_ id: String) {
    note = nil
    if let s = store.stay(id) {
      if s.ended && connected {
        // on its way back this moment: taken anew once it has arrived
        wanted = id
        stage = .fetching(s.name)
        giveUpLater()
      } else {
        resume(s)
      }
      return
    }
    guard connected else {
      note = "Open Tama on your iPhone."
      return idle()
    }
    take(id)
  }

  /// The Back button in the game: the Tama goes home and the games are shown.
  func leave() {
    guard let id = playing else {
      if wanted != nil {
        abandon()
        idle()
      }
      return
    }
    finish(id)
    idle()
  }

  /// What was being fetched is not wanted any more: a Tama that is already here goes back.
  private func abandon() {
    guard let id = wanted else { return }
    wanted = nil
    if let s = store.stay(id), !s.ended { sendHome(s) }
  }

  // ---- taking and playing ----

  private func take(_ id: String) {
    wanted = id
    stage = .fetching(phoneGames.first { $0.id == id }?.name ?? "your Tama")
    var f: [String: Any] = ["id": id]
    if let r = store.dumpRev(id) { f["rev"] = r }
    sendToPhone?(TvMessage("take", f))
    giveUpLater()
  }

  private func giveUpLater() {
    asked += 1
    let mine = asked
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
      guard let self = self, self.asked == mine, self.wanted != nil, case .fetching = self.stage else { return }
      self.abandon()
      self.note = "Your iPhone did not answer."
      self.idle()
    }
  }

  private func resume(_ s: Stay) {
    var s = s
    s.ended = false
    s.flying = false
    store.put(s)
    guard store.dumpRev(s.id) == s.rev else {
      // the ROM was cleared from this TV: the iPhone has it
      wanted = s.id
      stage = .fetching(s.name)
      if connected {
        sendToPhone?(TvMessage("dump", ["id": s.id]))
        giveUpLater()
      } else {
        note = "Open Tama on your iPhone."
      }
      return
    }
    guard let d = store.save(s.id) else {
      // nothing of it is left here: the iPhone has the last save that was sent
      store.end(s.id)
      note = "This Tama is on your iPhone."
      if connected { hello() }
      return idle()
    }
    store.put(s, save: d, file: true) // what the emulator works on, also after it was cleared
    wanted = nil
    asked += 1
    let why = player?.start(s, dump: store.dumpFile(s.id), save: store.saveFile(s.id))
    if let why = why {
      // back as it came; the ROM is fetched anew next time
      store.dropDump(s.id)
      sendHome(s)
      note = why
      return idle()
    }
    note = nil
    stage = .playing(s.id)
  }

  /// The game wrote its save.
  func saved() {
    guard let id = playing, var s = store.stay(id), let d = store.save(id) else { return }
    s.n += 1
    store.put(s, save: d)
    sendToPhone?(message(s, d, last: false))
  }

  /// The emulator stopped by itself.
  func broke(_ why: String) {
    guard let id = playing else { return }
    finish(id)
    note = why
    idle()
  }

  private func finish(_ id: String) {
    player?.stop()
    guard let s = store.stay(id), let d = store.save(id) else { return }
    store.put(s, save: d)
    sendHome(s)
  }

  /// The stay is over: its save goes to the iPhone, now or when it is there.
  private func sendHome(_ s: Stay) {
    var s = s
    s.ended = true
    s.n += 1
    store.put(s)
    returnSave(s)
  }

  private func returnSave(_ s: Stay) {
    guard let send = sendToPhone, let d = store.save(s.id) else { return }
    var s = s
    s.flying = true
    store.put(s)
    send(message(s, d, last: true))
  }

  private func message(_ s: Stay, _ d: Data, last: Bool) -> TvMessage {
    TvMessage("save", ["id": s.id, "lease": s.lease, "n": s.n, "final": last], body: d)
  }

  // ---- the iPhone ----

  func phoneConnected(_ send: @escaping (TvMessage) -> Void) {
    sendToPhone = send
    hello()
    for s in store.stays() {
      if s.id == playing {
        if s.n > s.sent, let d = store.save(s.id) { send(message(s, d, last: false)) }
      } else if s.ended {
        returnSave(s)
      } else if s.id == wanted {
        send(TvMessage("dump", ["id": s.id]))
        giveUpLater()
      }
    }
    onChange?()
  }

  private func hello() {
    sendToPhone?(TvMessage("holds", ["holds": store.stays().map { ["id": $0.id, "lease": $0.lease] }]))
  }

  func phoneGone() {
    sendToPhone = nil
    returned()
    if playing != nil { return } // it plays on; the saves follow when the iPhone is back
    if let w = wanted, store.stay(w) == nil { next = w }
    if wanted == nil || store.stay(wanted!) == nil { idle() }
  }

  func phoneSaid(_ m: TvMessage) {
    switch m.type {
    case "games":
      let list = m.head["games"] as? [[String: Any]] ?? []
      phoneGames = list.compactMap { g in (g["id"] as? String).map { Game(id: $0, name: g["name"] as? String ?? $0) } }
      onChange?()
      guard playing == nil, wanted == nil else { return }
      let last = list.first { ($0["last"] as? NSNumber)?.boolValue ?? false }?["id"] as? String
      let id = next ?? (greeted ? nil : last)
      greeted = true
      next = nil
      if let id = id, phoneGames.contains(where: { $0.id == id }) { play(id) } else { idle() }
    case "dump":
      guard let id = m.string("id"), let rev = m.string("rev"), let d = m.body else { return }
      guard store.putDump(id, rev: rev, d) else {
        store.dropDump(id)
        guard wanted == id else { return }
        abandon()
        note = "This Apple TV has no room for the game."
        return idle()
      }
      // a Tama that is already here was waiting for it
      if wanted == id, var s = store.stay(id) {
        s.rev = rev
        store.put(s)
        resume(s)
      }
    case "give":
      guard let id = m.string("id"), let lease = m.string("lease"), let d = m.body, TvSave.whole(d) else { return }
      let s = Stay(id: id, name: m.string("name") ?? id, lease: lease, key: UInt32(truncatingIfNeeded: m.int("key") ?? 0),
                   care: UInt32(truncatingIfNeeded: m.int("care") ?? 0), rev: m.string("rev") ?? "")
      store.put(s, save: d, file: true)
      // not wanted any more: straight back
      if wanted == id { resume(s) } else { sendHome(s) }
    case "refuse":
      guard let id = m.string("id"), wanted == id else { return }
      note = m.string("why")
      idle()
    case "saved":
      guard let id = m.string("id"), var s = store.stay(id), s.lease == m.string("lease") else { return }
      s.sent = max(s.sent, m.int("n") ?? 0)
      guard m.bool("final"), playing != id else { return store.put(s) }
      store.end(id)
      returned()
      if wanted == id { take(id) } else { onChange?() }
    case "recall":
      guard let id = m.string("id") else { return }
      guard let s = store.stay(id), s.lease == m.string("lease") else { return hello() }
      if playing == id {
        finish(id)
        note = "\(s.name) is on your iPhone now."
        idle()
      } else {
        if wanted == id { wanted = nil }
        sendHome(s)
        idle()
      }
    default: break
    }
  }
}
