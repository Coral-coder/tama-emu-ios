import Foundation
// Checks how one Tama is kept in step on several devices (ios/Shared/CloudTama.swift) and how its
// melody is played (ios/Shared/Melody.swift). Run by the workflows:
//   swiftc -o check ios/Shared/{TvWire,CloudTama,Melody}.swift ios/check/main.swift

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
  func open() { tama.claim("neon"); look() }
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
  phone.play(7); phone.tama.release("neon"); settle([phone, tv]); tv.look(); check(number(tv.file!) == 7, "the phone's last save counts")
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
do { // the TV's files were cleared: its own last save is still in iCloud
  let s = Sky(); let a = Device("tv", s, save(1)); a.open(); a.play(2); a.file = nil; a.look(); check(a.file.map(number) == 2, "comes back")
}
do { // broken bytes are nobody's Tama
  let s = Sky(); let a = Device("a", s, save(1)), b = Device("b", s); a.open(); a.play(2); settle([a, b]); var r = facts; r.version.saves = ["x": 99]; r.save = Packed.make(Data("TAMASAVE".utf8))
  b.box.here["save/x/neon"] = try! JSONEncoder().encode(r); b.box.here["save/y/neon"] = Data([1, 2, 3]); b.open(); check(b.file.map(number) == 2, "whole ones only")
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
