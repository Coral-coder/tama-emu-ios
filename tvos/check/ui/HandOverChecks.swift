import CoreImage
import Network
import XCTest

/// The Apple TV app in the simulator, played with the remote, with an iPhone's side of the
/// hand-over played by this test over the app's own encrypted connection. The "game" is our own
/// test program (see program/check.c), which shows on screen what reached it.
final class HandOverChecks: XCTestCase {
  private let pairing = TvPairing(id: "c4ec4000", key: Data(repeating: 0x5A, count: 32), host: "127.0.0.1", port: TvPairing.port)
  private var app: XCUIApplication!

  override func setUp() {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-pairing", "\"\(pairing.url!.absoluteString)\""]
  }

  func test1TheTamaComesOverPlaysAndGoesHome() throws {
    app.launch()
    sleep(3)
    let first = keep("1 waiting")
    // the code on the screen is one the iPhone can use
    let codes = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!.features(in: CIImage(cgImage: first))
    let read = try XCTUnwrap(codes.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first, "no code on the screen")
    let link = try XCTUnwrap(URL(string: read).flatMap { TvPairing(url: $0) })
    XCTAssertEqual(link.id, pairing.id)
    XCTAssertEqual(link.key, pairing.key)
    XCTAssertEqual(link.port, pairing.port)

    // a stranger without the key does not get in
    var wrong = pairing
    wrong.key = Data(repeating: 1, count: 32)
    let stranger = Phone(wrong)
    stranger.connect()
    sleep(3)
    XCTAssertFalse(stranger.ready)
    stranger.close()

    // the iPhone comes in; the game played last starts by itself
    let phone = Phone(pairing)
    phone.connect()
    try phone.expect("holds")
    phone.sendGames()
    var take = try phone.expect("take")
    XCTAssertNil(take.string("rev"))
    phone.send(TvMessage("dump", ["id": "check", "rev": "r1"], body: checkProgram))
    phone.give(lease: "l1", CheckSave.make(count: 3))
    var s = try shows("2 playing", pressed: 3)
    XCTAssertEqual(s.column, 8)

    // the remote: left edge, middle, right edge, Play/Pause, the pad's lower and upper edge
    push(.left)
    push(.select)
    push(.right)
    push(.playPause)
    for _ in 0..<3 { push(.down) }
    push(.up)
    s = try shows("3 played", pressed: 4)
    XCTAssertEqual(s.last, ["red", "green", "yellow", "magenta"])
    XCTAssertEqual(s.column, 10)
    // the save of that press comes over while it plays
    let during = try phone.expect("save") { CheckSave.count($0.body) == 4 }
    XCTAssertFalse(during.bool("final"))
    XCTAssertEqual(during.string("lease"), "l1")

    // Back: the Tama goes home, the app stays, with the list
    push(.menu)
    let home = try phone.expect("save") { $0.bool("final") }
    XCTAssertEqual(CheckSave.count(home.body), 4)
    XCTAssertTrue(TvSave.whole(home.body ?? Data()))
    sleep(2)
    keep("4 games")
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertTrue(app.buttons["Check"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Check"].hasFocus, app.debugDescription)

    // chosen again: the ROM is still here
    push(.select)
    take = try phone.expect("take")
    XCTAssertEqual(take.string("rev"), "r1")
    phone.give(lease: "l2", home.body!)
    _ = try shows("5 again", pressed: 4)
    push(.select)
    _ = try phone.expect("save") { CheckSave.count($0.body) == 5 }

    // the power goes, with the iPhone away: it plays on from there
    app.terminate()
    phone.close()
    app.launch()
    _ = try shows("6 after a power cut", pressed: 5)
    push(.select)
    _ = try shows("7 without the iPhone", pressed: 6)
    sleep(3)

    // the iPhone is back and wants it
    let later = Phone(pairing)
    later.connect()
    let holds = try later.expect("holds")
    XCTAssertEqual((holds.head["holds"] as? [[String: Any]])?.first?["lease"] as? String, "l2")
    later.sendGames()
    _ = try later.expect("save") { CheckSave.count($0.body) == 6 }
    later.send(TvMessage("recall", ["id": "check", "lease": "l2"]))
    let back = try later.expect("save") { $0.bool("final") }
    XCTAssertEqual(CheckSave.count(back.body), 6)
    sleep(2)
    keep("8 called back")

    // left with the TV button: it goes home from the background
    push(.select)
    _ = try later.expect("take")
    later.give(lease: "l3", back.body!)
    _ = try shows("9 once more", pressed: 6)
    push(.home)
    let last = try later.expect("save") { $0.bool("final") }
    XCTAssertEqual(last.string("lease"), "l3")
    XCTAssertEqual(CheckSave.count(last.body), 6)
    later.close()
  }

  /// The care over the game (opened for the test: the simulator's remote has no pad to swipe on).
  func test2TheNannyIsChosenOnTheTV() throws {
    app.launchArguments += ["-care", "YES"]
    app.launch()
    let phone = Phone(pairing)
    phone.connect()
    try phone.expect("holds")
    phone.sendGames()
    if try phone.expect("take").string("rev") == nil { phone.send(TvMessage("dump", ["id": "check", "rev": "r1"], body: checkProgram)) }
    phone.give(lease: "c1", CheckSave.make(count: 2))
    let off = app.buttons["Nanny: Off"], on = app.buttons["Nanny: On"]
    XCTAssertTrue(off.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(off.hasFocus, app.debugDescription)
    sleep(1)
    keep("10 care")
    push(.select)
    XCTAssertTrue(on.waitForExistence(timeout: 5), app.debugDescription)
    push(.down)
    push(.select)
    XCTAssertTrue(app.buttons["Keep fed: On"].waitForExistence(timeout: 5), app.debugDescription)
    push(.up)
    push(.up)
    push(.select) // no pet in the test program
    keep("11 care chosen")
    // Back closes it; nothing of this reached the game
    push(.menu)
    sleep(1)
    XCTAssertFalse(on.exists)
    var s = try shows("12 care closed", pressed: 2)
    XCTAssertEqual(s.last, ["other", "other", "other", "other"])
    push(.select)
    s = try shows("13 played on", pressed: 3)
    // and it stays chosen
    push(.menu)
    let home = try phone.expect("save") { $0.bool("final") }
    sleep(2)
    push(.select)
    _ = try phone.expect("take")
    phone.give(lease: "c2", home.body!)
    XCTAssertTrue(on.waitForExistence(timeout: 20), app.debugDescription)
    XCTAssertTrue(app.buttons["Keep fed: On"].exists)
    push(.menu)
    push(.menu)
    _ = try phone.expect("save") { $0.bool("final") }
    phone.close()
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
        throw Phone.Fault.timeout
      }
      usleep(300_000)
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

/// The iPhone's side.
final class Phone {
  enum Fault: Error { case timeout }

  private let queue = DispatchQueue(label: "phone")
  private let channel: TvChannel
  private let lock = NSLock()
  private var heard: [TvMessage] = []
  private var up = false
  var ready: Bool { lock.withLock { up } }

  init(_ p: TvPairing) {
    channel = TvChannel(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p.port)!, using: TvChannel.parameters(p)), queue: queue)
    channel.onReady = { [weak self] in self?.lock.withLock { self?.up = true } }
    channel.onMessage = { [weak self] m in
      guard let self = self else { return }
      self.lock.withLock { self.heard.append(m) }
      if m.type == "save" {
        // every save is confirmed, as the iPhone does once it has written it
        self.channel.send(TvMessage("saved", ["id": m.string("id")!, "lease": m.string("lease")!, "n": m.int("n")!, "final": m.bool("final")]))
      }
    }
  }

  func connect() { channel.start() }
  func close() { queue.sync { channel.close() } }
  func send(_ m: TvMessage) { queue.async { self.channel.send(m) } }
  func sendGames() { send(TvMessage("games", ["games": [["id": "check", "name": "Check", "last": true]]])) }
  func give(lease: String, _ save: Data) {
    send(TvMessage("give", ["id": "check", "name": "Check", "lease": lease, "key": 0, "care": 0, "rev": "r1"], body: save))
  }

  /// The next message of this kind (that fits); those before it are done with.
  @discardableResult
  func expect(_ type: String, _ fits: (TvMessage) -> Bool = { _ in true }) throws -> TvMessage {
    let end = Date() + 40
    while Date() < end {
      let m: TvMessage? = lock.withLock {
        guard let i = heard.firstIndex(where: { $0.type == type && fits($0) }) else { return nil }
        let m = heard[i]
        heard.removeSubrange(0...i)
        return m
      }
      if let m = m { return m }
      usleep(100_000)
    }
    XCTFail("no \(type) came; heard \(lock.withLock { heard.map { "\($0.head)" } }), connected \(ready)")
    throw Fault.timeout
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
