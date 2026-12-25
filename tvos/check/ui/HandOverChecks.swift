import Network
import XCTest

/// The Apple TV app in the simulator, played with the remote, with an iPhone's side of the one Tama
/// played by this test: a folder stands in for iCloud, and the two also meet over the app's own
/// encrypted connection. The "game" is our own test program (see program/check.c), which shows on
/// screen what reached it.
final class HandOverChecks: XCTestCase {
  private let pairing = TvPairing(id: "c4ec4000", key: Data(repeating: 0x5A, count: 32), host: "127.0.0.1", port: TvPairing.port)
  private var app: XCUIApplication!
  private var sky = ""

  override func setUp() {
    continueAfterFailure = false
    sky = "/tmp/tama-sky-" + UUID().uuidString
    app = XCUIApplication()
    app.launchArguments = ["-pairing", "\"\(pairing.url!.absoluteString)\"", "-cloud", sky]
  }

  func test1TheTamaGoesOnWhereverItIsOpened() throws {
    app.launch()
    sleep(3)
    keep("1 nothing yet")

    // it lives on the iPhone; the TV hears of it, and where this TV is, the iPhone reads in iCloud
    let phone = Phone(sky, "check", "Check")
    phone.open()
    phone.play(CheckSave.make(count: 3))
    XCTAssertTrue(app.staticTexts["Check"].waitForExistence(timeout: 20), app.debugDescription)
    keep("2 the ROM is needed")
    let where_ = try XCTUnwrap(phone.tv())
    XCTAssertEqual(where_.id, pairing.id)
    XCTAssertEqual(where_.key, pairing.key)
    XCTAssertEqual(where_.port, pairing.port)
    XCTAssertNil(phone.taken)

    // a stranger without the key does not get in
    var wrong = pairing
    wrong.key = Data(repeating: 1, count: 32)
    let stranger = Phone(sky, "check", "Check")
    stranger.connect(wrong)
    sleep(3)
    XCTAssertFalse(stranger.ready)
    stranger.leaveNetwork()

    // the iPhone comes near and gives the ROM; the TV takes the Tama over, with the last save
    phone.connect(pairing)
    try eventually("the ROM is asked for") { phone.romsSent == 1 }
    try eventually("the TV takes it") { phone.taken == "Apple TV" }
    phone.play(CheckSave.make(count: 3))
    phone.leave()
    var s = try shows("3 playing", pressed: 3)
    XCTAssertEqual(s.column, 8)

    // the remote: left edge, middle, right edge, Play/Pause, the pad's lower and upper edge
    push(.left)
    push(.select)
    push(.right)
    push(.playPause)
    for _ in 0..<3 { push(.down) }
    push(.up)
    s = try shows("4 played", pressed: 4)
    XCTAssertEqual(s.last, ["red", "green", "yellow", "magenta"])
    XCTAssertEqual(s.column, 10)
    // the save of that press is with the iPhone while it plays
    try eventually("the save comes over") { phone.newest == 4 }

    // Back: the Tama is free, the app stays, with the list
    push(.menu)
    try eventually("the TV has left it") { phone.free }
    XCTAssertTrue(app.buttons["Check"].waitForExistence(timeout: 5))
    sleep(1)
    keep("5 games")
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(app.buttons["Check"].hasFocus, app.debugDescription)

    // chosen again: the ROM is still here
    push(.select)
    _ = try shows("6 again", pressed: 4)
    push(.select)
    try eventually("saved") { phone.newest == 5 }

    // the power goes, with the iPhone away: it plays on from there
    app.terminate()
    phone.leaveNetwork()
    app.launch()
    _ = try shows("7 after a power cut", pressed: 5)
    push(.select)
    _ = try shows("8 without the iPhone", pressed: 6)

    // it is opened on the iPhone: the TV stops, and the iPhone has the last save
    phone.open()
    try eventually("the TV leaves it") { phone.arrived }
    XCTAssertEqual(phone.takeOver(), 6)
    XCTAssertTrue(app.staticTexts["Check is on your iPhone now."].waitForExistence(timeout: 5), app.debugDescription)
    sleep(1)
    keep("9 opened on the iPhone")
    phone.play(CheckSave.make(count: 7))

    // and back on the TV, while the iPhone still has it; left with the TV button
    push(.select)
    try eventually("the TV takes it") { phone.taken == "Apple TV" }
    phone.leave()
    _ = try shows("10 back on the TV", pressed: 7)
    push(.home)
    try eventually("left from the background") { phone.free }
    XCTAssertEqual(phone.newest, 7)
    XCTAssertEqual(phone.asides, 0)
  }

  /// The care over the game (opened for the test: the simulator's remote has no pad to swipe on).
  func test2TheNannyIsChosenOnTheTV() throws {
    let phone = Phone(sky, "care", "Care check")
    phone.play(CheckSave.make(count: 2))
    app.launchArguments += ["-care", "YES"]
    app.launch()
    try eventually("the TV is there") { phone.tv() != nil }
    phone.connect(pairing)
    let off = app.buttons["Nanny: Off"], on = app.buttons["Nanny: On"]
    XCTAssertTrue(off.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(off.hasFocus, app.debugDescription)
    sleep(1)
    keep("11 care")
    push(.select)
    XCTAssertTrue(on.waitForExistence(timeout: 5), app.debugDescription)
    push(.down)
    push(.select)
    XCTAssertTrue(app.buttons["Keep fed: On"].waitForExistence(timeout: 5), app.debugDescription)
    try eventually("the iPhone knows") { phone.nanny && phone.keep == 1 }
    push(.up)
    push(.up)
    push(.select) // no pet in the test program
    keep("12 care chosen")
    // Back closes it; nothing of this reached the game
    push(.menu)
    sleep(1)
    XCTAssertFalse(on.exists)
    var s = try shows("13 care closed", pressed: 2)
    XCTAssertEqual(s.last, ["other", "other", "other", "other"])
    push(.select)
    s = try shows("14 played on", pressed: 3)
    // and it stays chosen
    push(.menu)
    try eventually("left") { phone.free }
    let row = app.buttons["Care check"]
    XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
    for _ in 0..<3 where !row.hasFocus { push(.up) }
    push(.select)
    XCTAssertTrue(on.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(app.buttons["Keep fed: On"].exists)
    push(.menu)
    push(.menu)
    try eventually("left again") { phone.free }
    phone.leaveNetwork()
  }

  private func eventually(_ what: String, _ f: () -> Bool) throws {
    let end = Date() + 40
    while !f() {
      if Date() > end {
        keep(what + " (did not happen)")
        XCTFail("did not happen: \(what); in iCloud: \((try? FileManager.default.contentsOfDirectory(atPath: sky)) ?? [])")
        throw Fault.timeout
      }
      RunLoop.current.run(until: Date() + 0.2)
    }
  }

  /// Pressed as long as a thumb does it (press alone is over in 10 ms, before the program looks).
  private func push(_ b: XCUIRemote.Button) { XCUIRemote.shared.press(b, forDuration: 0.12) }

  // ---- the screen ----

  private struct Seen {
    var pressed: Int
    var column: Int?
    var last: [String]
  }

  @discardableResult
  private func keep(_ name: String) -> CGImage {
    let shot = XCUIScreen.main.screenshot()
    let a = XCTAttachment(screenshot: shot)
    a.name = name
    a.lifetime = .keepAlways
    add(a)
    return shot.image.cgImage!
  }

  /// Waits until the program shows that B was pressed this often.
  private func shows(_ name: String, pressed: Int) throws -> Seen {
    let end = Date() + 40
    while true {
      let s = look(XCUIScreen.main.screenshot().image.cgImage!)
      if s?.pressed == pressed {
        sleep(1) // the presses made just now have all arrived
        return try XCTUnwrap(look(keep(name)))
      }
      if Date() > end {
        keep(name + " (not seen)")
        XCTFail("\(name): expected \(pressed), saw \(String(describing: s))")
        throw Fault.timeout
      }
      RunLoop.current.run(until: Date() + 0.3)
    }
  }

  private func look(_ im: CGImage) -> Seen? {
    let w = im.width, h = im.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
    // the game's 128 x 128 are 1024 points in the middle of 1920 x 1080
    let k = Double(w) / 1920
    func at(_ x: Int, _ y: Int) -> String {
      let i = (Int((28 + 8 * (Double(y) + 0.5)) * k) * w + Int((448 + 8 * (Double(x) + 0.5)) * k)) * 4
      let r = px[i] > 150, g = px[i + 1] > 150, b = px[i + 2] > 150
      switch (r, g, b) {
      case (true, true, true): return "white"
      case (true, false, false): return "red"
      case (false, true, false): return "green"
      case (true, true, false): return "yellow"
      case (true, false, true): return "magenta"
      case (false, false, true): return "blue"
      default: return "other"
      }
    }
    guard ["blue", "red", "green", "yellow", "magenta"].contains(at(4, 104)) else { return nil }
    return Seen(pressed: (0..<8).filter { at($0 * 16 + 12, 12) == "white" }.count,
                column: (0..<16).first { at($0 * 8 + 4, 60) == "white" },
                last: (0..<4).map { at($0 * 32 + 16, 120) })
  }
}

enum Fault: Error { case timeout }

/// The iPhone's side: the same rules and the same box as its app has (CloudBridge, TvBridge).
/// Everything on the main queue.
final class Phone {
  private let box: RelayBox
  private let cloud: CloudTama
  private let facts: CloudTama.Record
  private var id: String { facts.id }
  private var file: Data?
  private var waits: CloudTama.Before?
  private var channel: TvChannel?
  private(set) var ready = false
  private(set) var romsSent = 0
  private(set) var asides = 0

  init(_ sky: String, _ id: String, _ name: String) {
    let own = UserDefaults(suiteName: "phone-" + UUID().uuidString)!
    box = RelayBox(sky: FolderBox(sky, changed: {}), home: HomeBox(own))
    cloud = CloudTama(me: "phone", name: "iPhone", box: box, memory: HomeBox(own))
    facts = CloudTama.Record(id: id, name: name, key: 0, keep: 0, nanny: false, rom: "r1", version: .init(), at: 0, save: Data())
    cloud.putAside = { [weak self] _, _, _ in self?.asides += 1 }
  }

  // ---- the Tama ----

  func open() { waits = cloud.claim(id) }
  /// The device it was on has left it.
  var arrived: Bool { waits.map { !cloud.waits(id, for: $0) } ?? true }
  /// The save it goes on with here.
  func takeOver() -> Int? {
    if let r = cloud.newer(id, here: file) { file = Packed.open(r.save) }
    return CheckSave.count(file)
  }

  func play(_ save: Data) {
    file = save
    cloud.saved(save, facts, played: 5)
  }

  func leave() { cloud.place(id, .left) }
  var taken: String? { cloud.taken(id) }
  var free: Bool { cloud.holder(id)?.on == .left }
  /// The count in the save that counts now, whoever wrote it.
  var newest: Int? { CheckSave.count(cloud.games().first { $0.id == id }.flatMap { Packed.open($0.save) }) }
  var nanny: Bool { cloud.care(id)?.nanny ?? false }
  var keep: UInt32? { cloud.care(id)?.keep }

  // ---- the TV on the home network ----

  func tv() -> TvPairing? {
    box.keys().first { $0.hasPrefix("tv/") }.flatMap { box.get($0) }.flatMap { String(data: $0, encoding: .utf8) }.flatMap { URL(string: $0) }.flatMap { TvPairing(url: $0) }
  }

  func connect(_ p: TvPairing) {
    let c = TvChannel(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p.port)!, using: TvChannel.parameters(p)), queue: .main)
    channel = c
    c.onReady = { [weak self, weak c] in
      self?.ready = true
      self?.box.link("tv") { k, v in c?.send(TvMessage("key", ["key": k], body: v)) }
    }
    c.onMessage = { [weak self, weak c] m in
      guard let self = self else { return }
      if m.type == "key", let k = m.string("key"), let v = m.body { self.box.hear(k, v, from: "tv") }
      if m.type == "rom", let id = m.string("id") {
        c?.send(TvMessage("rom", ["id": id, "rev": "r1"], body: checkProgram))
        self.romsSent += 1
      }
    }
    c.start()
  }

  func leaveNetwork() {
    box.link("tv", nil)
    channel?.close()
    channel = nil
    ready = false
  }
}

/// A save of the test program: one page of the flash with its count.
enum CheckSave {
  static func make(count: UInt32) -> Data {
    var d = Data("TAMASAVE".utf8)
    func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    put(3)
    let now = UInt64(Date().timeIntervalSince1970)
    put(UInt32(truncatingIfNeeded: now))
    put(UInt32(truncatingIfNeeded: now >> 32))
    for _ in 0..<4 { put(0) } // the counter, the alarm and its state, no registers
    put(1)
    put(0xEFE)
    put(4096)
    put(0x4B43_4843)
    put(count)
    d.append(Data(count: 4096 - 8))
    return d
  }

  static func count(_ save: Data?) -> Int? {
    guard let d = save, let r = d.range(of: Data("CHCK".utf8)), r.upperBound + 4 <= d.endIndex else { return nil }
    return Int(d[r.upperBound])
  }
}
