import Foundation
// Checks the TV's own side of the one Tama: what it keeps in its files (TamaStore) under the seat all
// devices share (ios/check has the rest), the pad and the nanny. Run by the Apple TV workflow:
//   swiftc -o check ios/Shared/{TvWire,CloudTama,TamaSeat}.swift tvos/Tama/{TamaStore,PadTracker,Care}.swift tvos/check/main.swift
func check(_ c: Bool, _ w: String, line: Int = #line) { if !c { print("FAIL line \(line): \(w)"); failures += 1 } else { passed += 1 } }
var failures = 0, passed = 0
func saveOf(_ v: UInt8, t: UInt32 = 1000) -> Data {
  var b = Data("TAMASAVE".utf8)
  func w(_ x: UInt32) { b.append(contentsOf: [UInt8(x & 255), UInt8(x >> 8 & 255), UInt8(x >> 16 & 255), UInt8(x >> 24 & 255)]) }
  w(3); w(t); w(0); w(7); w(6); w(1); w(1); w(0x304); w(7); w(1); w(0xEFE); w(4); b.append(contentsOf: [1,2,3,v]); return b
}
final class Player: SeatPlayer {
  var on: String?; var save: URL?; var starts: [UInt8] = []; var dumps: [Int] = []
  func start(_ g: CloudTama.Record, dump: URL, save: URL) -> String? { on = g.id; self.save = save; dumps.append((try! Data(contentsOf: dump)).count); starts.append((try! Data(contentsOf: save)).last!); return nil }
  func stop() { on = nil }
  func write(_ v: UInt8) { try! saveOf(v, t: 1000 + UInt32(v)).write(to: save!) }
}
final class Box: CloudBox { var d: [String: Data] = [:]; func get(_ k: String) -> Data? { d[k] }; func set(_ v: Data?, _ k: String) { d[k] = v }; func keys() -> [String] { Array(d.keys) }; func sync() {} }
let facts = CloudTama.Record(id: "neon", name: "Neon", key: 5, keep: 3, nanny: true, careAt: 7, rom: "r1", version: .init(), at: 0, save: Data())
var world = 0
func setUp() -> (UserDefaults, URL, Box, CloudTama, Player, () -> (TamaStore, TamaSeat)) {
  world += 1; let name = "tvtest\(ProcessInfo.processInfo.processIdentifier)-\(world)"; let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name)
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(name), sky = Box(), home = Box(), pl = Player()
  return (d, root, sky, CloudTama(me: "phone", name: "iPhone", box: sky, memory: Box()), pl, { pl.on = nil; let s = TamaStore(defaults: d, root: root)
    return (s, TamaSeat(cloud: CloudTama(me: "tv", name: "Apple TV", box: sky, memory: home), player: pl, files: s, bold: true, later: { _, _ in })) }) }
do { // the ROM comes once; the save through iCloud; the power goes; tvOS clears the files
  let (_, root, _, ph, pl, make) = setUp(); var (store, seat) = make(); var asked: [String?] = []; store.onWant = { asked.append(store.wanted) }
  seat.appear(); check(seat.stage == .empty, "nothing yet"); ph.saved(saveOf(1), facts, played: 5); seat.changed(); check(seat.stage == .rom("Neon") && asked == ["neon"], "\(seat.stage) \(asked)"); check(ph.holder("neon") == nil, "it stays where it is until then")
  check(store.putDump("neon", rev: "r1", Data(count: 77)), "written"); seat.romCame("neon"); check(seat.stage == .playing("neon") && pl.starts == [1] && pl.dumps == [77] && asked == ["neon", nil], "\(seat.stage) \(asked)")
  pl.write(2); seat.saved(); check(ph.newer("neon", here: saveOf(1)).flatMap { Packed.open($0.save) }?.last == 2, "in iCloud"); check(ph.care("neon")! == (3, true, 7), "with its care")
  seat.choose(keep: 8, nanny: false); check(ph.care("neon")!.keep == 8 && !ph.care("neon")!.nanny, "chosen here, known there")
  (store, seat) = make(); seat.appear(); check(pl.starts == [1, 2] && store.games().map(\.keep) == [8], "after a power cut \(pl.starts)")
  pl.write(3); seat.saved(); seat.disappear(); try! FileManager.default.removeItem(at: root); (store, seat) = make(); seat.appear(); check(seat.stage == .rom("Neon") && store.wanted == "neon", "the ROM again \(seat.stage)")
  _ = store.putDump("neon", rev: "r1", Data(count: 77)); seat.romCame("neon"); check(pl.starts == [1, 2, 3], "the save came from iCloud \(pl.starts)")
}
do { // from the first version: the lent Tama goes on, with what was chosen for it
  struct Stay: Codable { var id, name: String; var key, care: UInt32; var lease, rev: String; var n: Int }
  struct Choice: Codable { var nanny: Bool; var keep, phone: UInt32 }
  for cleared in [false, true] { let (d, root, _, ph, pl, make) = setUp(); let dir = root.appendingPathComponent("neon"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try! Data(count: 9).write(to: dir.appendingPathComponent("dump.bin")); try! Data("r9".utf8).write(to: dir.appendingPathComponent("dump.rev")); if !cleared { try! saveOf(6).write(to: dir.appendingPathComponent("game.save")) }
    d.set(["neon"], forKey: "stays"); d.set(try! JSONEncoder().encode(Stay(id: "neon", name: "Neon", key: 5, care: 1, lease: "L", rev: "r9", n: 4)), forKey: "stay.neon"); d.set(Packed.make(saveOf(6)), forKey: "save.neon"); d.set(try! JSONEncoder().encode(Choice(nanny: true, keep: 2, phone: 1)), forKey: "care.neon")
    let (store, seat) = make(); seat.appear(); check(pl.starts == [6], "\(cleared): goes on \(pl.starts) \(seat.stage)"); check(ph.games().map(\.name) == ["Neon"] && ph.care("neon")!.keep == 2 && ph.care("neon")!.nanny, "and is in iCloud now"); check(d.object(forKey: "stays") == nil && store.games().count == 1, "once") }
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
}
print(failures == 0 ? "ok, \(passed) checks" : "\(failures) failed"); exit(failures == 0 ? 0 : 1)
