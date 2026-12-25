import AVFoundation
import Foundation
import WatchKit

/// The running Paradise on the watch: the native core (same as the phone's) paced to real time.
final class Console: ObservableObject, SeatPlayer {
  static let shared = Console()

  @Published private(set) var image: CGImage?
  @Published private(set) var speed: Double = 0
  /// The game wrote its save; the console stopped by itself (on the main queue).
  var onSaved: (() -> Void)?
  var onStopped: (() -> Void)?

  private var t: OpaquePointer?
  // The console runs on a thread of its own, flat out (the watch's processor is the limit), and
  // the screen gets finished pictures; every call into the core goes through this lock.
  private let core = NSLock()
  private let emu = DispatchQueue(label: "tama.watch.emu", qos: .userInteractive)
  private var looping = false
  private var due: Double = 0
  private var owed: Double = 0  // seconds the clock still owes (time that could not be run)
  private var last = Date()
  private var lastSave = Date()
  private var lastPicture = Date.distantPast
  private var awayAt: Date?
  private var quietSince = Date.distantPast
  private let noteAt = UnsafeMutablePointer<UInt64>.allocate(capacity: 64)
  private let noteHz = UnsafeMutablePointer<Float>.allocate(capacity: 64)
  private let fb = UnsafeMutablePointer<UInt16>.allocate(capacity: 128 * 128)
  private var rgba = [UInt8](repeating: 255, count: 128 * 128 * 4)
  private let tone = WatchTone()
  private let cps = Double(tama_cycles_per_second())

  private func withCore<R>(_ f: (OpaquePointer) -> R) -> R? {
    core.lock()
    defer { core.unlock() }
    guard let t = t else { return nil }
    return f(t)
  }

  static let pinA: UInt32 = 0x09, pinB: UInt32 = 0x0B, pinC: UInt32 = 0x0A, pinWheel: UInt32 = 0x08
  static let enc1: UInt32 = 0x20, enc2: UInt32 = 0x21

  func start(_ g: CloudTama.Record, dump: URL, save: URL) -> String? {
    stop()
    guard let t = tama_new() else { return "The emulator did not start." }
    let r = tama_load(t, dump.path, g.key, 1)
    guard r == 1 else {
      tama_free(t)
      return r == 0 ? "The firmware stays locked (wrong key)." : "The dump could not be loaded."
    }
    guard tama_open_save(t, save.path) == 1 else {
      // never on without its save: that would be a new game in the Tama's place
      tama_free(t)
      return "The save could not be read."
    }
    tama_sync_clock(t, Console.localSeconds())
    tama_auto_date(t, 180)
    tama_auto_care(t, g.keep)
    core.lock()
    self.t = t
    core.unlock()
    awayAt = nil
    run()
    return nil
  }

  /// Local time in seconds since 2025-01-01, the firmware's epoch.
  static func localSeconds() -> UInt64 {
    let now = Date()
    let local = now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: now)) - 1_735_689_600
    return UInt64(max(0, local))
  }

  private func run() {
    guard !looping, t != nil else { return }
    looping = true
    last = Date()
    due = 0
    emu.async { [weak self] in self?.loop() }
  }

  private func pause() {
    looping = false
    wake.signal()
    emu.sync {}  // the loop has stopped
    tone.silence()
  }

  private func loop() {
    while looping {
      let behind = step()
      // while the console sleeps (its screen off) a tenth of a second between looks is plenty;
      // a key or the crown cuts the wait short
      if !behind { wake.wait(timeout: .now() + (asleep ? 0.1 : 0.004)) }
    }
  }
  private let wake = DispatchSemaphore(value: 0)
  private var asleep = false
  private func nudge() {
    if asleep { wake.signal() }
  }

  /// One slice of the console. True when it is behind real time (run again at once).
  private func step() -> Bool {
    core.lock()
    guard let t = t else {
      core.unlock()
      return false
    }
    let now = Date()
    var dt = now.timeIntervalSince(last)
    last = now
    if dt > 2 {
      tama_advance(t, UInt32(dt))
      dt -= floor(dt)
    }
    due += cps * dt
    // what the watch cannot run in time is skipped by the clock (the pet's time stays right)
    let cap = cps * 0.25
    if due > cap {
      owed += (due - cap) / cps
      due = cap
      if owed >= 1 {
        tama_advance(t, UInt32(owed))
        owed -= floor(owed)
      }
    }
    let want = UInt64(max(0, due))
    let done = want > 0 ? tama_run(t, want, 30) : 0
    due -= Double(done)
    let changed = tama_screen(t, fb) != 0
    let note = tama_note(t)
    // the melody: each change of the note is stamped with the console's clock
    let n = Int(tama_note_events(t, noteAt, noteHz, 64))
    let notes = (0..<n).map { (at: Double(noteAt[$0]) / cps, hz: Double(noteHz[$0])) }
    let clock = Double(tama_clock(t)) / cps
    let stopped = tama_running(t) == 0
    asleep = tama_idle_seconds(t) > 0
    core.unlock()

    let ratio = dt > 0 ? min(1, Double(done) / (cps * dt)) : 1
    // the picture, at most 20 times a second
    if changed && now.timeIntervalSince(lastPicture) > 0.05 {
      lastPicture = now
      let img = picture()
      DispatchQueue.main.async { [weak self] in
        self?.image = img
        self?.speed = (self?.speed ?? 0) * 0.8 + 0.2 * ratio
      }
    }
    tone.play(notes, until: clock)
    if note > 0 {
      if now.timeIntervalSince(quietSince) > 3 { DispatchQueue.main.async { WKInterfaceDevice.current().play(.notification) } }
      quietSince = .distantFuture
    } else if quietSince == .distantFuture {
      quietSince = now
    }
    if now.timeIntervalSince(lastSave) > 60 {
      lastSave = now
      DispatchQueue.main.async { [weak self] in self?.saveNow() }
    }
    if stopped {
      looping = false
      DispatchQueue.main.async { [weak self] in self?.onStopped?() }
    }
    return due > cps * 0.02
  }

  private func picture() -> CGImage? {
    for i in 0..<(128 * 128) {
      let v = fb[i]
      rgba[i * 4] = UInt8((Int(v >> 11) & 31) * 255 / 31)
      rgba[i * 4 + 1] = UInt8((Int(v >> 5) & 63) * 255 / 63)
      rgba[i * 4 + 2] = UInt8((Int(v) & 31) * 255 / 31)
    }
    let data = Data(rgba) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    return CGImage(width: 128, height: 128, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128 * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  /// Leaves the game, with its save written.
  func stop() {
    pause()
    guard t != nil else { return }
    core.lock()
    if let t = t {
      tama_release_all(t)
      _ = tama_write_save(t)
      tama_free(t)
    }
    t = nil
    core.unlock()
    image = nil
  }

  /// The wrist goes down: the console rests, its save written.
  func rest() {
    guard t != nil else { return }
    if awayAt == nil { awayAt = Date() }
    releaseAll()
    pause()
    saveNow()
  }

  /// And comes up again: the console's clock catches up with the time away.
  func resume() {
    guard t != nil else { return }
    if let a = awayAt {
      let s = Date().timeIntervalSince(a)
      if s > 2 { _ = withCore { tama_advance($0, UInt32(min(s, Double(UInt32.max)))) } }
    }
    awayAt = nil
    run()
  }

  private func saveNow() {
    lastSave = Date()
    if (withCore { tama_write_save($0) }) == 1 { onSaved?() }
  }

  func press(_ pin: UInt32) {
    WKInterfaceDevice.current().play(.click)
    _ = withCore { tama_press($0, pin) }
    nudge()
  }

  func release(_ pin: UInt32) {
    _ = withCore { tama_release($0, pin) }
  }

  /// The game's own sitter looks after the pet now: all other care waits.
  var sitter: Bool { withCore { tama_sitter($0) } == 1 }

  /// Feeds (1), plays (2), cures (4). False: no pet found.
  func care(_ what: UInt32) -> Bool {
    return withCore { tama_care($0, what) } == 1
  }

  /// The reset button on the back of the toy (the save stays).
  func reset() {
    saveNow()
    _ = withCore { t -> Void in
      tama_reset(t)
      if tama_sync_clock(t, Console.localSeconds()) > 0 { tama_auto_date(t, 180) }
    }
  }

  func releaseAll() {
    _ = withCore { tama_release_all($0) }
  }

  /// One detent of the crown: a step of the wheel, played by the core in console time.
  func turn(_ right: Bool) {
    _ = withCore { tama_turn($0, right ? 1 : 0) }
    nudge()
  }
}

/// The toy's buzzer: the melody through the watch's speaker.
final class WatchTone {
  private let engine = AVAudioEngine()
  private var node: AVAudioSourceNode?
  private let melody = Melody()

  init() { melody.volume = 0.8 }

  /// Changes of the note (when, on the console's clock in seconds, and to what; 0: silence), and
  /// how far the console has run.
  func play(_ notes: [(at: Double, hz: Double)], until: Double) {
    melody.add(notes, until: until)
    // not running (not begun, the route was not ready, an interruption): try (again)
    if notes.contains(where: { $0.hz > 20 }), !engine.isRunning { begin() }
  }

  func silence() { melody.silence() }

  private func begin() {
    // Every step can fail on the watch (no route, a format the hardware does not take): then the
    // game simply stays silent, it must never take the app down.
    // .playback, not .ambient: ambient sound is muted by the watch's Silent Mode, and the toy's
    // buzzer is the point (mixed with other audio, not stopping it).
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
    } catch {
      return
    }
    if engine.isRunning { return }
    if node != nil {
      // a second try after a failed start: the source is already attached
      engine.prepare()
      try? engine.start()
      return
    }
    let out = engine.mainMixerNode.outputFormat(forBus: 0)
    let rate = out.sampleRate > 8000 ? out.sampleRate : 44100
    guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return }
    let n = AVAudioSourceNode(format: fmt) { [melody] silent, _, count, abl -> OSStatus in
      let bufs = UnsafeMutableAudioBufferListPointer(abl)
      guard let first = bufs.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
      silent.pointee = ObjCBool(melody.render(first, Int(count), rate: rate))
      return noErr
    }
    engine.attach(n)
    engine.connect(n, to: engine.mainMixerNode, format: fmt)
    node = n
    engine.prepare()
    do {
      try engine.start()
    } catch {
      engine.detach(n)
      node = nil
    }
  }
}
