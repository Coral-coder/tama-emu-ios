import Foundation
// Checks the TV's side of the hand-over (TamaSession, TamaStore) against an iPhone played by the test, with
// what can go wrong: no power, no network, cleared storage, lost answers. Run by the Apple TV workflow:
//   swiftc -o check ios/Shared/TvWire.swift tvos/Tama/{TamaStore,TamaSession,PadTracker,Care}.swift tvos/check/main.swift
func check(_ c: Bool, _ w: String, line: Int = #line) { if !c { print("FAIL line \(line): \(w)"); failures += 1 } else { passed += 1 } }
var failures = 0, passed = 0
func saveOf(_ v: UInt8, t: UInt32 = 1000) -> Data {
  var b = Data("TAMASAVE".utf8)
  func w(_ x: UInt32) { b.append(contentsOf: [UInt8(x & 255), UInt8(x >> 8 & 255), UInt8(x >> 16 & 255), UInt8(x >> 24 & 255)]) }
  w(3); w(t); w(0); w(7); w(6); w(1); w(1); w(0x304); w(7); w(1); w(0xEFE); w(4); b.append(contentsOf: [1,2,3,v]); return b
}
final class Player: TamaPlayer {
  var on: String?; var save: URL?; var fail: String?; var starts: [UInt8] = []
  func start(_ s: Stay, dump: URL, save: URL) -> String? {
    if let f = fail { return f }
    check(FileManager.default.fileExists(atPath: dump.path), "dump there"); on = s.id; self.save = save
    starts.append((try! Data(contentsOf: save)).last!); return nil }
  func stop() { on = nil }
  func write(_ v: UInt8) { try! saveOf(v).write(to: save!) }
}
final class Phone {
  var lease: String?; var now: UInt8 = 1; var n = 0; var got: [String] = []; var archived: [UInt8] = []; var closed: [String:Int] = [:]
  var session: TamaSession!; var line: [TvMessage] = []; var answer = true; var c = 0; var lastGame = true; var dumps = 0
  func connect() { session.phoneConnected { [weak self] m in self?.line.append(TvReaderTest.round(m)) }
    say(TvMessage("games", ["games": [["id": "neon", "name": "Neon Planets", "last": lastGame]]])) }
  func say(_ m: TvMessage) { session.phoneSaid(TvReaderTest.round(m)) }
  func dump() { dumps += 1; say(TvMessage("dump", ["id": "neon", "rev": "r1"], body: Data(repeating: 9, count: 5000))) }
  func pump() { while !line.isEmpty { let m = line.removeFirst(); got.append(m.type); guard answer else { continue }
    switch m.type {
    case "holds": let h = m.head["holds"] as! [[String: Any]]; let held = h.first { $0["id"] as? String == "neon" }?["lease"] as? String
      if let l = lease, held != l { closed[l] = n; lease = nil }
      if let x = held, x != lease { say(TvMessage("recall", ["id": "neon", "lease": x])) }
    case "take": c += 1; lease = "L\(c)"; n = 0
      if m.string("rev") != "r1" { dump() }
      say(TvMessage("give", ["id": "neon", "name": "Neon Planets", "lease": lease!, "key": 0x5AAF34FB, "care": 3, "rev": "r1"], body: saveOf(now)))
    case "dump": dump()
    case "save": let l = m.string("lease")!, k = m.int("n")!, last = m.bool("final"); check(TvSave.whole(m.body!), "whole")
      if l == lease { if k > n { now = m.body!.last!; n = k }; if last { closed[l] = n; lease = nil } ; say(TvMessage("saved", ["id": "neon", "lease": l, "n": k, "final": last])) }
      else if last { if k > closed[l] ?? 0 { archived.append(m.body!.last!); closed[l] = k }; say(TvMessage("saved", ["id": "neon", "lease": l, "n": k, "final": true])) }
    default: break } } }
}
enum TvReaderTest { static func round(_ m: TvMessage) -> TvMessage { let d = m.encoded()!; let r = TvReader(); var out: [TvMessage] = []
  var i = 0; while i < d.count { let k = min(Int.random(in: 1...900), d.count - i); out += try! r.feed(Data(d[i..<i+k])); i += k }
  check(out.count == 1 && out[0].body == (m.body?.isEmpty == false ? m.body : nil), "frame"); return out[0] } }
var world = 0
func setUp() -> (UserDefaults, URL, Phone, Player, () -> TamaSession) {
  world += 1; let name = "tvtest\(ProcessInfo.processInfo.processIdentifier)-\(world)"; let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(name); let ph = Phone(); let pl = Player()
  return (d, root, ph, pl, { let s = TamaSession(store: TamaStore(defaults: d, root: root), player: pl); ph.session = s; pl.on = nil; ph.line = []; return s }) }

do { // first start: last game opens by itself; saves; leave
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); check(s.stage == .waiting, "waiting")
  ph.connect(); ph.pump(); check(s.stage == .playing("neon"), "\(s.stage)"); check(pl.starts == [1], "save"); check(ph.dumps == 1, "dump")
  pl.write(2); s.saved(); ph.pump(); check(ph.now == 2, "streamed"); check(ph.lease == "L1", "lease")
  pl.write(3); s.leave(); check(pl.on == nil, "stopped"); check(s.stage == .games, "\(s.stage)"); ph.pump(); check(ph.now == 3 && ph.lease == nil, "home")
  // again from the list: no ROM sent twice
  ph.now = 4; s.play("neon"); ph.pump(); check(s.stage == .playing("neon"), "again"); check(pl.starts == [1, 4] && ph.dumps == 1, "no dump")
  // opened on the phone
  pl.write(5); ph.say(TvMessage("recall", ["id": "neon", "lease": ph.lease!])); check(pl.on == nil, "stops"); check(s.note == "Neon Planets is on your iPhone now.", s.note ?? "-"); ph.pump(); check(ph.now == 5 && ph.lease == nil, "recalled")
  check(s.stage == .games, "list"); ph.say(TvMessage("games", ["games": [["id": "neon", "name": "Neon Planets", "last": true]]])); check(s.stage == .games, "does not reopen")
}
do { // app left and reopened
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); ph.connect(); ph.pump(); pl.write(7)
  var home = false; s.close { home = true }; check(!home, "waits"); ph.pump(); check(home, "done"); check(ph.now == 7 && ph.lease == nil, "home"); s.phoneGone()
  s.open(); check(s.stage == .waiting, "\(s.stage)"); ph.lastGame = false; ph.connect(); ph.pump(); check(s.stage == .playing("neon"), "comes back by itself \(s.stage)"); check(pl.starts.last == 7, "7")
}
do { // power lost while playing, then on again without and with the phone
  let (_, _, ph, pl, make) = setUp(); var s = make(); s.open(); ph.connect(); ph.pump(); pl.write(2); s.saved(); ph.pump(); pl.write(3)
  s = make(); s.open(); check(s.stage == .playing("neon"), "goes on"); check(pl.starts.last == 3, "newest file"); pl.write(4); s.saved(); ph.connect(); ph.pump(); check(ph.now == 4 && ph.archived.isEmpty, "caught up"); s.leave(); ph.pump(); check(ph.lease == nil && ph.now == 4, "home")
}
do { // storage cleared while off: save from the settings, ROM from the phone
  let (_, root, ph, pl, make) = setUp(); var s = make(); s.open(); ph.connect(); ph.pump(); pl.write(2); s.saved(); ph.pump(); pl.write(3); s.saved(); ph.line = []
  try! FileManager.default.removeItem(at: root); s = make(); s.open(); check(s.stage == .fetching("Neon Planets"), "\(s.stage)"); check(s.note == "Open Tama on your iPhone.", "note")
  ph.connect(); ph.pump(); check(s.stage == .playing("neon"), "\(s.stage)"); check(pl.starts.last == 3, "save 3 survived"); check(ph.dumps == 2, "ROM again"); s.leave(); ph.pump(); check(ph.now == 3 && ph.lease == nil, "home")
}
do { // everything cleared
  let (d, root, ph, pl, make) = setUp(); var s = make(); s.open(); ph.connect(); ph.pump(); pl.write(2); s.saved(); ph.pump()
  try! FileManager.default.removeItem(at: root); for k in d.dictionaryRepresentation().keys { d.removeObject(forKey: k) }
  s = make(); s.open(); check(s.stage == .waiting, "waiting"); ph.connect(); ph.pump(); check(s.stage == .playing("neon"), "taken anew \(s.stage)"); check(pl.starts.last == 2 && ph.lease == "L2", "from the phone")
}
do { // Wi-Fi drops, play goes on, left without the phone, phone comes later
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); ph.connect(); ph.pump(); s.phoneGone(); check(s.stage == .playing("neon"), "plays on"); pl.write(6); s.saved(); pl.write(7)
  var home = false; s.close { home = true }; check(home, "no wait without the phone"); check(ph.now == 1, "not yet"); check(s.games.count == 1, "still listed")
  s.open(); check(s.stage == .playing("neon"), "offline it goes on here"); check(pl.starts.last == 7, "7"); s.leave(); ph.connect(); ph.pump(); check(ph.now == 7 && ph.lease == nil && ph.archived.isEmpty, "home later \(ph.now)")
}
do { // the last confirmation got lost
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); ph.connect(); ph.pump(); pl.write(5); ph.answer = false; s.close {}; ph.pump(); ph.answer = true
  s.phoneGone(); s.open(); check(s.stage == .games, "waits \(s.stage)"); ph.connect(); ph.pump(); check(s.stage == .playing("neon"), "\(s.stage)"); check(ph.now == 5 && ph.archived.isEmpty, "once"); check(pl.starts.last == 5, "5")
}
do { // the phone went on without the TV
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); ph.connect(); ph.pump(); s.phoneGone(); pl.write(8); s.saved(); ph.closed[ph.lease!] = ph.n; ph.lease = nil; ph.now = 40
  ph.connect(); ph.pump(); check(ph.now == 40, "not overwritten \(ph.now)"); check(ph.archived == [8], "kept beside \(ph.archived)"); check(pl.on == nil && s.stage == .games, "stopped"); s.play("neon"); ph.pump(); check(pl.starts.last == 40, "40")
}
do { // Back while it is on its way; refused; a ROM that does not start
  let (_, _, ph, pl, make) = setUp(); let s = make(); s.open(); ph.connect(); s.leave(); check(s.stage == .games, "\(s.stage)"); ph.pump(); check(ph.lease == nil && ph.now == 1 && pl.on == nil, "straight back")
  s.play("neon"); ph.line = []; ph.say(TvMessage("refuse", ["id": "neon", "why": "no"])); check(s.note == "no" && s.stage == .games, "refused")
  pl.fail = "It does not start."; s.play("neon"); ph.pump(); check(s.note == "It does not start." && ph.lease == nil && ph.now == 1, "home unharmed"); pl.fail = nil; let k = ph.dumps; s.play("neon"); ph.pump(); check(ph.dumps == k + 1 && s.stage == .playing("neon"), "ROM fetched anew")
  s.leave(); s.play("neon"); check(s.stage == .fetching("Neon Planets"), "waits for the way home"); ph.pump(); check(s.stage == .playing("neon"), "then taken anew \(s.stage)")
}
do { // pairing link
  var p = TvPairing.fresh(); p.host = "192.168.1.20"; let u = p.url!; check(TvPairing(url: u) == p, "\(u)"); check(TvPairing(url: URL(string: "https://tv?id=1")!) == nil, "other"); check(TvPairing(url: URL(string: "tamatools://tv?id=zz&k=1")!) == nil, "bad")
  let r = TvReader(); do { _ = try r.feed(Data([255,255,255,255,0])); check(false, "garbled") } catch { check(true, "") }
}
do { // the dial
  let d = DialTracker(); var t = 0
  for i in 0...60 { let a = Double.pi / 2 - Double(i) / 60 * 2 * .pi; t += d.move(Float(cos(a)), Float(sin(a))) }
  check(t == 14 || t == 15, "once round clockwise \(t)"); _ = d.move(0, 0); t = 0
  for i in 0...30 { let a = Double(i) / 60 * 2 * .pi; t += d.move(Float(cos(a)), Float(sin(a))) }; check(t == -7, "half round back \(t)"); _ = d.move(0, 0)
  t = d.move(-0.9, 0) + d.move(-0.88, 0.1) + d.move(0, 0) + d.move(0.9, 0); check(t == 0, "taps do not turn it \(t)"); t = 0; for i in 0...20 { t += d.move(Float(i) / 200, 0.1) }; check(t == 0, "middle")
}
do { // the pad: a swipe down opens the care and never turns the dial; going round is never one
  func touch(_ p: PadTracker, _ path: [(Double, Double)], _ secs: Double, push: Bool = false) -> (Int, Bool) { var c = 0, s = false; let n = 40
    for i in 0...n { let u = Double(i) / Double(n) * Double(path.count - 1); let k = min(Int(u), path.count - 2); let f = u - Double(k)
      let m = p.move(Float(path[k].0 + (path[k + 1].0 - path[k].0) * f), Float(path[k].1 + (path[k + 1].1 - path[k].1) * f), at: 5 + secs * Double(i) / Double(n)); c += m.clicks; check(!m.swipedDown, "only when lifted")
      if push, i == 20 { p.pressed() } }
    let m = p.move(0, 0, at: 5 + secs + 0.01); c += m.clicks; s = m.swipedDown; return (c, s) }
  let p = PadTracker()
  for x in stride(from: -0.45, through: 0.45, by: 0.15) { for lean in [-0.25, 0.0, 0.25] { let r = touch(p, [(x, 0.8), (x + lean, -0.7)], 0.25); check(r == (0, true), "swipe at \(x) leaning \(lean): \(r)") } }
  check(touch(p, [(0.05, 0.3), (0.1, -0.7)], 0.2) == (0, true), "a short one from the middle")
  check(touch(p, [(0, -0.7), (0, 0.8)], 0.25) == (0, false), "up"); check(touch(p, [(-0.8, 0.1), (0.8, 0.1)], 0.25) == (0, false), "across")
  check(!touch(p, [(0, 0.8), (0, -0.7)], 2.5).1, "too slow"); check(!touch(p, [(0, 0.8), (0, -0.7)], 0.3, push: true).1, "pushed in on the way")
  check(!touch(p, [(0, 0.8), (0, -0.7), (0, 0.6)], 0.4).1, "down and up again"); check(!touch(p, [(0.8, 0.7), (0.85, -0.7)], 0.25).1, "along the right edge")
  check(touch(p, [(0, -0.8), (0.02, -0.82)], 0.1) == (0, false), "a push on the lower edge")
  for r in [0.55, 0.65, 0.75, 0.85, 1.0] { for from in 0..<36 { for way in [-1.0, 1.0] { for turns in [0.25, 0.5, 1.0] { for secs in [0.2, 0.5, 1.5] {
    let a0 = Double(from) / 36 * 2 * .pi; let path = (0...48).map { i -> (Double, Double) in let a = a0 + way * turns * 2 * .pi * Double(i) / 48; return (r * cos(a), r * sin(a)) }
    let d = DialTracker(); var alone = 0; for i in 0...40 { let u = Double(i) / 40 * 48; let k = min(Int(u), 47); let f = u - Double(k); alone += d.move(Float(path[k].0 + (path[k+1].0 - path[k].0) * f), Float(path[k].1 + (path[k+1].1 - path[k].1) * f)) }
    let t = touch(p, path, secs); check(t == (alone, false), "round \(r) from \(from) way \(way) turns \(turns) in \(secs): \(t) \(alone)") } } } } }
}
do { // the nanny does what the iPhone's does, and says it
  func pet(_ h: Int, _ f: Int, _ s: Int) -> Pet { Pet(character: 7, stage: 4, hunger: h, happy: f, sick: s, level: 1) }
  check(Care.nanny(pet(6, 20, 0)) == (8, nil), "tidies up and says nothing"); check(Care.nanny(pet(3, 9, 0)) == (8, nil), "no need yet")
  check(Care.nanny(pet(2, 20, 0)) == (8 | 1 | 64, "The nanny fed it (hunger was 2 of 6)."), "hungry")
  check(Care.nanny(pet(0, 8, 1)) == (8 | 4 | 1 | 2 | 64, "The nanny gave medicine (it was sick), fed it (hunger was 0 of 6), played with it (happiness was 8 of 20)."), "all")
  var kept = pet(0, 0, 0); kept.sitter = true; check(Care.nanny(kept) == (0, nil), "the game's own sitter is there: hands off")
  check(Care.withCheer(8) == 8 && Care.withCheer(3) == 67 && Care.withCheer(0) == 0, "cheer")
  let (d, root, _, _, _) = setUp(); let s = TamaStore(defaults: d, root: root)
  check(s.care("a", phone: 3) == CareChoice(nanny: false, keep: 3, phone: 3), "the iPhone's"); s.setCare("a", CareChoice(nanny: true, keep: 8, phone: 3))
  check(s.care("a", phone: 3) == CareChoice(nanny: true, keep: 8, phone: 3), "chosen here"); check(s.care("a", phone: 1) == CareChoice(nanny: true, keep: 1, phone: 1), "chosen anew there"); check(s.care("b", phone: 0) == CareChoice(), "another game")
}
print(failures == 0 ? "ok, \(passed) checks" : "\(failures) failed"); exit(failures == 0 ? 0 : 1)
