import Foundation
// Checks how one Tama is kept in step on several devices (ios/Shared/CloudTama.swift) and how its
// melody is played (ios/Shared/Melody.swift). Run by the workflows:
//   swiftc -o check ios/Shared/{TvWire,CloudTama,TamaSeat,RelayBox,Melody}.swift ios/check/main.swift

var failures = 0, passed = 0
func check(_ c: Bool, _ w: @autoclosure () -> String, line: Int = #line) { if c { passed += 1 } else { failures += 1; if failures < 30 { print("FAIL line \(line): \(w())") } } }
struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }

/// iCloud's store as devices see it: each has its own copy; writes travel late, in any order by
/// key, and not at all without internet.
final class Sky { var truth: [String: (Data?, Int)] = [:]; var count = 0 }
final class Copy: CloudBox {
  let sky: Sky; var online = true; var here: [String: Data] = [:]; var out: [(String, Data?)] = []; var seen: [String: Int] = [:]
  init(_ s: Sky) { sky = s }
  func get(_ k: String) -> Data? { here[k] }
  func set(_ d: Data?, _ k: String) { here[k] = d; out.append((k, d)) }
  func keys() -> [String] { Array(here.keys) }
  func sync() {}
  /// Some of what is under way arrives. [all]: everything.
  func travel(_ g: inout Dice, all: Bool = false) {
    guard online else { return }
    while !out.isEmpty, all || Bool.random(using: &g) { let (k, d) = out.removeFirst(); sky.count += 1; sky.truth[k] = (d, sky.count); seen[k] = sky.count }
    for (k, v) in sky.truth where v.1 > seen[k] ?? 0 && !out.contains(where: { $0.0 == k }) && (all || Bool.random(using: &g)) { here[k] = v.0; seen[k] = v.1 }
  }
}
final class Shelf: CloudBox { var d: [String: Data] = [:]; func get(_ k: String) -> Data? { d[k] }; func set(_ v: Data?, _ k: String) { d[k] = v }; func keys() -> [String] { Array(d.keys) }; func sync() {} }

/// A save with a number in it, written at a time.
func save(_ v: UInt32, at t: UInt32 = 1000) -> Data {
  var b = Data("TAMASAVE".utf8)
  func w(_ x: UInt32) { b.append(contentsOf: [UInt8(x & 255), UInt8(x >> 8 & 255), UInt8(x >> 16 & 255), UInt8(x >> 24 & 255)]) }
  w(3); w(t); w(0); w(7); w(6); w(1); w(0); w(1); w(0xEFE); w(4); w(v); return b
}
func number(_ d: Data) -> UInt32 { [UInt8](d.suffix(4)).enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) } }
let facts = CloudTama.Record(id: "neon", name: "Neon", key: 1, keep: 0, nanny: false, rom: "r1", version: .init(), at: 0, save: Data())

final class Device {
  let box: Copy; let shelf = Shelf(); let tama: CloudTama; var file: Data?; var aside: [UInt32] = []
  init(_ n: String, _ s: Sky, _ f: Data? = nil) { box = Copy(s); file = f; tama = CloudTama(me: n, name: n, box: box, memory: shelf); tama.putAside = { [unowned self] _, d, _ in aside.append(number(d)) } }
  /// Opens the game: takes the newest.
  func open() { _ = tama.claim("neon"); look() }
  func look() { if let r = tama.newer("neon", here: file) { file = Packed.open(r.save) } }
  func play(_ v: UInt32, _ secs: Double = 60, at: UInt32 = 1000) { file = save(v, at: at); tama.saved(file!, facts, played: secs) }
}
var g = Dice(s: 0x9E37_79B9_7F4A_7C15)
func settle(_ d: [Device]) { for _ in 0..<3 { d.forEach { $0.box.online = true; $0.box.travel(&g, all: true) }; d.forEach { $0.box.travel(&g, all: true) } } }

do { // the phone has the Tama already; TV and Watch have none
  let s = Sky(); let phone = Device("phone", s, save(5)), tv = Device("tv", s), watch = Device("watch", s)
  phone.open(); check(number(phone.file!) == 5, "its own stays"); phone.play(6); settle([phone, tv, watch])
  tv.open(); check(tv.file.map(number) == 6, "the TV has it"); settle([phone, tv, watch])
  check(phone.tama.taken("neon") == "tv", "the phone hears of it"); check(tv.tama.taken("neon") == nil, "the TV has it")
  phone.play(7); phone.tama.place("neon", .left); settle([phone, tv]); tv.look(); check(number(tv.file!) == 7, "the phone's last save counts")
  tv.play(8); settle([phone, tv, watch]); watch.open(); check(watch.file.map(number) == 8, "the Watch goes on"); phone.look(); check(number(phone.file!) == 8, "and the phone")
  check(phone.aside.isEmpty && tv.aside.isEmpty && watch.aside.isEmpty, "nothing was put aside")
  phone.file = save(3); phone.look(); check(number(phone.file!) == 3, "a backup restored here is new, not old"); phone.play(4); settle([phone, tv]); tv.look(); check(number(tv.file!) == 4, "and goes to the others")
}
do { // the first time with iCloud: the phone's and the Watch's copies, the Watch's older
  let s = Sky(); let phone = Device("phone", s, save(9, at: 5000)), watch = Device("watch", s, save(2, at: 1000))
  for d in [phone, watch] { d.look(); d.tama.tell(d.file!, facts) }
  settle([phone, watch]); phone.look(); watch.look(); check(number(phone.file!) == 9 && number(watch.file!) == 9, "the newer counts: \(number(phone.file!)) \(number(watch.file!))"); check(phone.aside + watch.aside == [2, 2] || (phone.aside + watch.aside).allSatisfy { $0 == 2 }, "the older is kept aside")
}
do { // both open at once, no internet on one: the longer played goes on, the other is kept
  let s = Sky(); let a = Device("a", s, save(1)), b = Device("b", s); a.open(); a.play(10); settle([a, b]); b.open(); settle([a, b])
  a.box.online = false; a.play(11, 600); a.play(12, 600); b.play(20, 60); b.play(21, 60); settle([a, b]); b.look(); a.look()
  check(number(a.file!) == 12 && number(b.file!) == 12, "\(number(a.file!)) \(number(b.file!))"); check(b.aside == [21] && a.aside == [21], "\(a.aside) \(b.aside)")
  b.play(30); settle([a, b]); a.look(); check(number(a.file!) == 30, "one line again"); a.look(); b.look(); check(a.aside == [21] && b.aside == [21], "put aside once")
}
do { // the game is reset by hand on one device: it starts anew everywhere
  let s = Sky(); let a = Device("a", s, save(1)), b = Device("b", s); a.open(); a.play(2); settle([a, b]); b.open(); b.play(3); settle([a, b]); a.look(); a.file = nil; a.tama.reset("neon"); a.look(); check(a.file == nil, "stays reset")
  a.play(50); settle([a, b]); b.look(); check(b.file.map(number) == 50 && b.aside.isEmpty, "\(b.file.map(number) ?? 0) \(b.aside)")
}
do { // the TV's files were cleared: its own last save is still in iCloud
  let s = Sky(); let a = Device("tv", s, save(1)); a.open(); a.play(2); a.file = nil; a.look(); check(a.file.map(number) == 2, "comes back")
}
do { // broken bytes are nobody's Tama
  let s = Sky(); let a = Device("a", s, save(1)), b = Device("b", s); a.open(); a.play(2); settle([a, b]); var r = facts; r.version.saves = ["x": 99]; r.save = Packed.make(Data("TAMASAVE".utf8))
  b.box.here["save/x/neon"] = try! JSONEncoder().encode(r); b.box.here["save/y/neon"] = Data([1, 2, 3]); b.open(); check(b.file.map(number) == 2, "whole ones only")
}
do { // the quick ways beside iCloud: the last written counts, whichever way it came
  let s = Sky(), a = Copy(s), b = Copy(s), c = Copy(s), kept = Shelf(); var t = 100.0; let A = RelayBox(sky: a, home: Shelf(), clock: { t }), B = RelayBox(sky: b, home: kept, clock: { t }), C = RelayBox(sky: c, home: Shelf(), clock: { t })
  func d(_ x: String) -> Data { Data(x.utf8) }; var way: [(String, Data)] = []; var news = 0; B.onNews = { news += 1 }
  A.set(d("1"), "save/a/neon"); A.link("b") { k, v in way.append((k, v)) }; check(way.count == 1, "told what there is"); t = 101; A.set(d("2"), "save/a/neon"); A.set(d("x"), "tv/a"); check(way.count == 3, "and what comes")
  C.link("b") { B.hear($0, $1, from: "c") }; B.link("c") { C.hear($0, $1, from: "b") }
  B.hear(way[1].0, way[1].1, from: "a"); check(B.get("save/a/neon") == d("2") && news == 1, "at once"); B.hear(way[0].0, way[0].1, from: "a"); check(B.get("save/a/neon") == d("2") && news == 1, "an older one does not come back"); check(C.get("save/a/neon") == d("2"), "passed on")
  B.hear(way[2].0, way[2].1, from: "a"); check(B.get("tv/a") == nil, "only saves and who has them")
  check(RelayBox(sky: b, home: kept, clock: { t }).get("save/a/neon") == d("2"), "still there after a restart")
  a.travel(&g, all: true); b.travel(&g, all: true); check(B.get("save/a/neon") == d("2"), "iCloud says the same"); t = 50; A.set(d("3"), "save/a/neon"); a.travel(&g, all: true); b.travel(&g, all: true); check(B.get("save/a/neon") == d("3"), "a clock that was set back does no harm")
  B.set(d("mine"), "has/b/neon"); B.set(nil, "has/b/neon"); check(B.get("has/b/neon") == nil, "gone")
}
// anything at all, in any order, on three devices: nothing is lost, nothing goes back, all end up the same
for round in 0..<3000 {
  let s = Sky(); let all = [Device("phone", s, save(1)), Device("watch", s), Device("tv", s)]; var next: UInt32 = 1; var from: [UInt32: UInt32] = [:]
  func line(_ v: UInt32) -> Set<UInt32> { var r: Set<UInt32> = [v]; var x = v; while let p = from[x] { r.insert(p); x = p }; return r }
  all[0].open(); all[0].play(1); if round % 2 == 0 { settle(all) }
  for _ in 0..<Int.random(in: 5...40, using: &g) { let d = all.randomElement(using: &g)!
    switch Int.random(in: 0..<10, using: &g) {
    case 0: d.box.online.toggle()
    case 1...3: let was = d.file.map(number); d.look(); if let w = was, let n = d.file.map(number), n != w { check(!line(w).contains(n), "round \(round): went back from \(w) to \(n)"); check(line(n).contains(w) || all.contains { $0.aside.contains(w) }, "round \(round): \(w) lost for \(n)") }
    case 4...6: if let f = d.file { next += 1; from[next] = number(f); d.play(next, Double.random(in: 1...300, using: &g), at: 1000 + next) }
    default: all.forEach { $0.box.travel(&g) } } }
  settle(all); all.forEach { $0.look() }; settle(all); all.forEach { $0.look() }
  let end = Set(all.map { $0.file.map(number) ?? 0 }); check(end.count == 1, "round \(round): \(end)")
  let kept = all.reduce(line(end.first!)) { $0.union($1.aside.reduce(Set()) { $0.union(line($1)) }) }
  check((1...next).allSatisfy { kept.contains($0) }, "round \(round): lost \((1...next).filter { !kept.contains($0) }) of \(next), ended \(end)")
}

// ---- the seat: TV and Watch, with an iPhone beside them ----

/// Time that passes only when the test says so.
final class Clock { var t = 0.0; var due: [(Double, () -> Void)] = []
  func pass(_ s: Double) { t += s; while let i = due.firstIndex(where: { $0.0 <= t }) { due.remove(at: i).1() } } }
final class Room: SeatPlayer, SeatFiles { let tama: CloudTama; let box: Copy; let shelf = Shelf(); var seat: TamaSeat!; let clock: Clock
  var saves: [String: Data] = [:]; var known: [String: CloudTama.Record] = [:]; var roms: [String: String] = [:]; var wanted: String?; var on: String?; var starts: [UInt32] = []; var unsaved: UInt32?
  init(_ n: String, _ s: Sky, _ c: Clock, bold: Bool) { box = Copy(s); clock = c; tama = CloudTama(me: n, name: n == "tv" ? "Apple TV" : "Apple Watch", box: box, memory: shelf)
    seat = TamaSeat(cloud: tama, player: self, files: self, bold: bold, now: { c.t }, later: { d, f in c.due.append((c.t + d, f)) }) }
  func start(_ g: CloudTama.Record, dump: URL, save: URL) -> String? { check(on == nil, "one at a time"); on = g.id; starts.append(number(saves[g.id]!)); return nil }
  func stop() { if let u = unsaved, let id = on { saves[id] = save(u); unsaved = nil }; on = nil }
  func games() -> [CloudTama.Record] { Array(known.values) }; func remember(_ g: CloudTama.Record) { known[g.id] = g }
  func save(_ id: String) -> Data? { saves[id] }; func put(_ id: String, _ d: Data) { check(on == nil, "never under a running game"); saves[id] = d }
  func saveFile(_ id: String) -> URL { URL(fileURLWithPath: "/" + id) }; func dump(_ id: String, _ rom: String) -> URL? { roms[id] == rom ? URL(fileURLWithPath: "/d") : nil }; func want(_ id: String?) { wanted = id }
  func plays(_ v: UInt32) { saves["neon"] = save(v); seat.saved() }
  private func save(_ v: UInt32) -> Data { main.save(v) } }
enum main { static func save(_ v: UInt32) -> Data { var b = Data("TAMASAVE".utf8); func w(_ x: UInt32) { b.append(contentsOf: [UInt8(x & 255), UInt8(x >> 8 & 255), UInt8(x >> 16 & 255), UInt8(x >> 24 & 255)]) }; w(3); w(2000 + v); w(0); w(7); w(6); w(1); w(0); w(1); w(0xEFE); w(4); w(v); return b } }
func world() -> (Sky, Clock, Device, Room, Room, () -> Void) { let s = Sky(), c = Clock(); let ph = Device("phone", s, save(1)), tv = Room("tv", s, c, bold: true), w = Room("watch", s, c, bold: false)
  tv.roms["neon"] = "r1"; w.roms["neon"] = "r1"; return (s, c, ph, tv, w, { settle([ph]); tv.box.travel(&g, all: true); w.box.travel(&g, all: true); settle([ph]); tv.box.travel(&g, all: true); w.box.travel(&g, all: true); tv.seat.changed(); w.seat.changed() }) }
do { // the TV is opened while the Tama lives on the phone
  let (_, c, ph, tv, w, go) = world(); tv.seat.appear(); check(tv.seat.stage == .empty, "nothing known yet"); ph.open(); ph.play(2); ph.tama.place("neon", .behind); go()
  check(tv.seat.stage == .coming("Neon", "phone"), "\(tv.seat.stage)"); check(ph.tama.taken("neon") == nil, "not heard yet"); go(); check(ph.tama.taken("neon") == "Apple TV", "asked for")
  ph.play(3); ph.tama.place("neon", .left); go(); check(tv.seat.stage == .playing("neon") && tv.starts == [3], "the last save: \(tv.seat.stage) \(tv.starts)")
  // the Watch does not take it off the TV's screen by itself, but when told to
  w.seat.appear(); check(w.seat.stage == .games && w.seat.note == "Neon is on your Apple TV now.", "\(w.seat.stage) \(w.seat.note ?? "-")"); tv.plays(4); tv.unsaved = 5; w.seat.open("neon"); go(); go(); go()
  check(tv.on == nil && tv.seat.note == "Neon is on your Apple Watch now.", "\(tv.seat.note ?? "-")"); check(w.starts == [5], "\(w.starts)"); w.plays(6); w.seat.disappear(); go(); tv.seat.disappear(); tv.seat.appear(); go(); check(tv.starts == [3, 6], "and back \(tv.starts)")
  ph.open(); go(); check(tv.on == nil, "gives it up"); ph.look(); check(number(ph.file!) == 6, "the phone goes on"); _ = c
}
do { // the phone does not answer (its power went): the TV goes on after a while; its late save counts if it was played longer
  let (_, c, ph, tv, _, go) = world(); ph.open(); ph.play(2); go(); ph.box.online = false; ph.play(3, 500); tv.seat.appear(); check(tv.seat.stage == .coming("Neon", "phone"), "asks"); c.pass(11); check(tv.starts == [2], "goes on with what there is \(tv.starts)")
  c.pass(60); tv.plays(10); go(); check(number(tv.saves["neon"]!) == 3 && tv.starts == [2, 3], "the longer one came: \(tv.starts)"); check(tv.on == "neon", "still played"); check(tv.tama.collectAside().map { number($0.save) } == [10], "the other is left for the backups")
  tv.seat.leave(); go(); let b = ph.tama.claim("neon"); check(b == nil, "free"); go()
}
do { // the phone never answers again: not waited for twice
  let (_, c, ph, tv, _, go) = world(); ph.open(); ph.play(2); go(); ph.box.online = false; tv.seat.appear(); c.pass(11); tv.plays(5); tv.seat.disappear(); tv.seat.appear(); check(tv.seat.stage == .playing("neon") && tv.starts == [2, 5], "\(tv.seat.stage) \(tv.starts)")
}
do { // while the ROM is not there the Tama stays on the phone, also when it is opened there meanwhile
  let (_, _, ph, tv, _, go) = world(); tv.roms = [:]; ph.open(); ph.play(2); go(); tv.seat.appear(); go(); check(tv.seat.stage == .rom("Neon") && ph.tama.taken("neon") == nil, "\(tv.seat.stage)"); ph.tama.place("neon", .behind); go(); ph.open(); ph.play(3); go(); check(tv.seat.stage == .rom("Neon") && tv.wanted == "neon", "still waits \(tv.seat.stage)")
  tv.roms["neon"] = "r1"; tv.seat.romCame("neon"); check(tv.seat.stage == .coming("Neon", "phone") && tv.wanted == nil, "\(tv.seat.stage)"); go(); go(); check(ph.tama.taken("neon") == "Apple TV", "asked"); ph.play(4); ph.tama.place("neon", .left); go(); check(tv.starts == [4], "\(tv.starts)")
  tv.roms = [:]; tv.seat.leave(); tv.seat.open("neon"); check(tv.seat.stage == .rom("Neon"), "cleared"); tv.seat.leave(); check(tv.seat.stage == .games && tv.wanted == nil && tv.tama.holder("neon")?.on == .left, "given up")
}
do { // no ROM yet: it is asked for once; no internet later: plays on from here
  let (_, _, ph, tv, _, go) = world(); tv.roms = [:]; ph.open(); ph.play(2); ph.tama.place("neon", .left); tv.seat.appear(); go(); check(tv.seat.stage == .rom("Neon") && tv.wanted == "neon", "\(tv.seat.stage)"); tv.roms["neon"] = "r1"; tv.seat.romCame("neon"); check(tv.seat.stage == .playing("neon"), "then plays"); check(tv.wanted == nil, "done")
  tv.box.online = false; tv.plays(3); tv.seat.leave(); check(tv.seat.stage == .games, "list"); tv.seat.open("neon"); check(tv.starts == [2, 3], "offline \(tv.starts)")
  // the ROM was changed on the phone
  tv.seat.leave(); tv.box.online = true; go(); ph.look(); var f = facts; f.rom = "r2"; ph.file = save(4); ph.tama.saved(ph.file!, f, played: 9); go(); tv.seat.open("neon"); check(tv.seat.stage == .rom("Neon"), "the new ROM first \(tv.seat.stage)")
}
do { // the care goes along, the last choice counts
  let (_, _, ph, tv, w, go) = world(); ph.open(); ph.play(2); ph.tama.place("neon", .left); go(); tv.seat.appear(); tv.seat.choose(keep: 9, nanny: true); go(); let c = ph.tama.care("neon"); check(c?.keep == 9 && c?.nanny == true, "chosen on the TV")
  tv.seat.leave(); go(); w.seat.open("neon"); check(w.known["neon"]?.keep == 9 && w.known["neon"]?.nanny == true, "on the Watch too")
}

// ---- the melody ----

/// Plays notes of real lengths while the sound is asked for in blocks as different systems do, and
/// compares what comes out with what was written.
func melody(block: Int, burst: Int, late: Double, slow: Double = 1) -> (lost: Int, wrong: Int, of: Int) {
  let rate = 48000.0; let m = Melody(); m.volume = 1; var notes: [(at: Double, hz: Double)] = []; var t = 0.5
  while t < 20 { for k in 0..<12 { notes.append((t, 1000 * pow(2, Double(k % 5) / 2))); t += [0.036, 0.045, 0.055, 0.055, 0.06, 0.09, 0.12, 0.25].randomElement(using: &g)!; if k % 3 == 2 { notes.append((t, 0)); t += 0.03 } }; notes.append((t, 0)); t += Double.random(in: 0.1...1.5, using: &g) }
  var console = 0.0, emu = 0.0, last = 0.0, due = 0.3, nominal = 0.3, fed = 0; var out: [Float] = []; var fb = [Float](repeating: 0, count: block)
  while console < t + 1 {
    if emu <= due { console += (emu - last) * slow; last = emu; var n: [(at: Double, hz: Double)] = []; while fed < notes.count, notes[fed].at <= console { n.append(notes[fed]); fed += 1 }; m.add(n, until: console); emu += Double.random(in: 0.006...0.014, using: &g) }
    else { for _ in 0..<burst { _ = m.render(&fb, block, rate: rate); out += fb }; nominal += Double(block * burst) / rate; due = nominal + Double.random(in: 0...late, using: &g) } }
  // what was heard: the pitch of each half wave; one at a change has a bit of both and goes with
  // the note before
  var heard: [(hz: Double, len: Double)] = []; var edge = 0; var i = 1
  while i < out.count {
    if (out[i] > 0) != (out[i - 1] > 0) || i == out.count - 1 {
      let half = Double(i - edge) / rate; edge = i
      let n = (0..<5).first { abs(half * 2 * 1000 * pow(2, Double($0) / 2) - 1) < 0.06 }
      if let n = n { let hz = 1000 * pow(2, Double(n) / 2); if let l = heard.last, l.hz == hz { heard[heard.count - 1].len += half } else { heard.append((hz, half)) } }
      else if half > 0.003 { heard.append((0, half)) }
      else if !heard.isEmpty { heard[heard.count - 1].len += half }
    }
    i += 1
  }
  heard = heard.filter { $0.hz > 0 }
  var a = 0, lost = 0, wrong = 0, of = 0
  for k in 0..<notes.count - 1 where notes[k].hz > 0 { of += 1; let want = (notes[k + 1].at - notes[k].at) / slow; var b = a; while b < min(heard.count, a + 5), abs(log2(heard[b].hz / notes[k].hz)) > 0.2 { b += 1 }
    if b < min(heard.count, a + 5) { if heard[b].len < notes[k + 1].at - notes[k].at - 0.015 || heard[b].len > want + 0.015 { wrong += 1 }; a = b + 1 } else { lost += 1 } }
  return (lost, wrong, of)
}
for (b, k, l) in [(256, 1, 0.002), (480, 1, 0.002), (1024, 1, 0.01), (2048, 1, 0.003), (4096, 1, 0.003), (1024, 4, 0.003), (4096, 2, 0.003), (4096, 4, 0.01)] {
  let r = melody(block: b, burst: k, late: l); check(r.lost == 0 && r.wrong <= (k > 1 ? 4 : 0), "blocks of \(b), \(k) at once: \(r)")
}
let r = melody(block: 1024, burst: 1, late: 0.003, slow: 0.8); check(r.lost <= 1 && r.wrong <= 6, "a console that is too slow plays slowly, whole: \(r)")

print(failures == 0 ? "ok, \(passed) checks" : "\(failures) failed"); exit(failures == 0 ? 0 : 1)
