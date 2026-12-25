import AVFoundation
import UIKit

/// The running Paradise: the native core (the iPhone's and the Watch's), paced to real time on a
/// thread of its own.
final class Emulator: SeatPlayer {
  static let pinA: UInt32 = 0x09, pinB: UInt32 = 0x0B, pinC: UInt32 = 0x0A, pinWheel: UInt32 = 0x08

  /// Called on the main queue: a new picture; the game wrote its save; the console stopped.
  var onPicture: ((CGImage) -> Void)?
  var onSaved: (() -> Void)?
  var onStopped: (() -> Void)?
  /// The nanny did something: what she says.
  var onNanny: ((String) -> Void)?
  /// How the game's pet is looked after by itself.
  var care = CareChoice() {
    didSet {
      core.lock()
      nanny = care.nanny
      if let t = t { tama_auto_care(t, Care.withCheer(care.keep)) }
      core.unlock()
    }
  }
  private var nanny = false // under the lock

  private var t: OpaquePointer?
  // every call into the core goes through this lock
  private let core = NSLock()
  private var looping = false
  private var ended: DispatchSemaphore?
  private let wake = DispatchSemaphore(value: 0)
  private var asleep = false
  private var run = 0 // tells one game's late calls from the next one's
  private let tone = Tone()
  private let cps = Double(tama_cycles_per_second())

  private var width = 128, height = 128
  private let fb = UnsafeMutablePointer<UInt16>.allocate(capacity: 160 * 128)
  private let noteAt = UnsafeMutablePointer<UInt64>.allocate(capacity: 64)
  private let noteHz = UnsafeMutablePointer<Float>.allocate(capacity: 64)

  /// Local time in seconds since 2025-01-01, the firmware's epoch.
  private static func localSeconds() -> UInt64 {
    let now = Date()
    return UInt64(max(0, now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: now)) - 1_735_689_600))
  }

  func start(_ s: CloudTama.Record, dump: URL, save: URL) -> String? {
    stop()
    guard let t = tama_new() else { return "The emulator did not start." }
    let r = tama_load(t, dump.path, s.key, 1)
    guard r == 1 else {
      tama_free(t)
      return r == 0 ? "This ROM stays locked: its key does not fit." : "The ROM could not be loaded."
    }
    guard tama_open_save(t, save.path) == 1 else {
      // never on without its save: that would be a new game in the Tama's place
      tama_free(t)
      return "The save could not be read."
    }
    var size: [UInt32] = [128, 128]
    tama_screen_size(t, &size)
    width = Int(size[0])
    height = Int(size[1])
    if tama_sync_clock(t, Emulator.localSeconds()) > 0 { tama_auto_date(t, 180) }
    care = CareChoice(nanny: s.nanny, keep: s.keep)
    tama_auto_care(t, Care.withCheer(care.keep))
    tama_stay_awake(t, 1) // no battery to save here: its screen stays on
    core.lock()
    self.t = t
    core.unlock()
    run += 1
    looping = true
    asleep = false
    tone.begin()
    let done = DispatchSemaphore(value: 0)
    ended = done
    let mine = run
    let th = Thread { [weak self] in
      self?.loop(mine)
      done.signal()
    }
    th.name = "tama.emulator"
    th.qualityOfService = .userInteractive
    th.start()
    return nil
  }

  func stop() {
    guard let t = t else { return }
    looping = false
    wake.signal()
    ended?.wait() // the thread is out of the core
    ended = nil
    run += 1
    tone.silence()
    core.lock()
    tama_release_all(t)
    _ = tama_write_save(t)
    tama_free(t) // writes the save once more, with the clock as it is now
    self.t = nil
    core.unlock()
  }

  func press(_ pin: UInt32) { keys { tama_press($0, pin) } }
  func release(_ pin: UInt32) { keys { tama_release($0, pin) } }
  func releaseAll() { keys { tama_release_all($0) } }

  /// Clicks of the dial, positive to the right.
  func turn(_ clicks: Int) {
    guard clicks != 0 else { return }
    keys { t in for _ in 0..<min(abs(clicks), 8) { tama_turn(t, clicks > 0 ? 1 : 0) } }
  }

  /// The pet as it is now, nil when none has hatched.
  func pet() -> Pet? { withCore { Emulator.pet($0) } ?? nil }

  private static func pet(_ t: OpaquePointer) -> Pet? {
    var o = [Int32](repeating: 0, count: 8)
    tama_pet(t, &o)
    guard o[0] == 1 else { return nil }
    let p = Pet(character: Int(o[1]), stage: Int(o[2]), hunger: Int(o[3]), happy: Int(o[4]), sick: Int(o[5]), level: Int(o[6]), sitter: tama_sitter(t) == 1)
    return p.exists ? p : nil
  }

  /// Care now, by the bits of [Care]. False: no pet yet.
  func look(after what: UInt32) -> Bool {
    let bits = Care.withCheer(what)
    let done = withCore { tama_care($0, bits) == 1 } ?? false
    // the new pose shows when the pet next idles: one step of the dial brings that on
    if done, bits & (Care.sleep | Care.wake | Care.cheer) != 0 { turn(1) }
    return done
  }

  @discardableResult
  private func withCore<R>(_ f: (OpaquePointer) -> R) -> R? {
    core.lock()
    defer { core.unlock() }
    return t.map(f)
  }

  private func keys(_ f: (OpaquePointer) -> Void) {
    withCore(f)
    if asleep { wake.signal() } // a key cuts the sleeping console's pause short
  }

  // ---- the thread ----

  private func loop(_ mine: Int) {
    var last = ProcessInfo.processInfo.systemUptime
    var due = 0.0 // cycles to run
    var owed = 0.0 // seconds the clock still has to skip
    var lastSave = last
    var lastNanny = last
    while looping {
      core.lock()
      guard let t = t else {
        core.unlock()
        return
      }
      let now = ProcessInfo.processInfo.systemUptime
      var dt = now - last
      last = now
      if dt > 2 {
        // held up: the console's clock kept counting
        tama_advance(t, UInt32(dt))
        dt -= floor(dt)
      }
      due += cps * dt
      let cap = cps * 0.25
      if due > cap {
        // what cannot be run in time is skipped by the clock, so the Tama's time stays right
        owed += (due - cap) / cps
        due = cap
        if owed >= 1 {
          tama_advance(t, UInt32(owed))
          owed -= floor(owed)
        }
      }
      if due >= 1 { due -= Double(tama_run(t, UInt64(due), 12)) }
      let changed = tama_screen_full(t, fb, 160 * 128) == 1
      // the melody: each change of the note is stamped with the console's clock
      let n = Int(tama_note_events(t, noteAt, noteHz, 64))
      let notes = (0..<n).map { (at: Double(noteAt[$0]) / cps, hz: Double(noteHz[$0])) }
      let clock = Double(tama_clock(t)) / cps
      asleep = tama_idle_seconds(t) > 0
      let stopped = tama_running(t) == 0
      var wrote = false
      if now - lastSave > 2 {
        lastSave = now
        wrote = tama_write_save(t) == 1
      }
      var did: String?
      if nanny, now - lastNanny > 20 {
        lastNanny = now
        if let p = Emulator.pet(t) {
          let n = Care.nanny(p)
          tama_care(t, n.bits)
          did = n.did
        }
      }
      core.unlock()

      if let did = did { DispatchQueue.main.async { [weak self] in if self?.run == mine { self?.onNanny?(did) } } }
      tone.play(notes, until: clock)
      if changed, let im = picture() {
        DispatchQueue.main.async { [weak self] in if self?.run == mine { self?.onPicture?(im) } }
      }
      if wrote { DispatchQueue.main.async { [weak self] in if self?.run == mine { self?.onSaved?() } } }
      if stopped {
        DispatchQueue.main.async { [weak self] in if self?.run == mine { self?.onStopped?() } }
        return
      }
      if due < cps * 0.02 { _ = wake.wait(timeout: .now() + (asleep ? 0.1 : 0.006)) }
    }
  }

  private func picture() -> CGImage? {
    let n = width * height
    var rgba = [UInt8](repeating: 255, count: n * 4)
    for i in 0..<n {
      let v = Int(fb[i])
      rgba[i * 4] = UInt8((v >> 11 & 31) * 255 / 31)
      rgba[i * 4 + 1] = UInt8((v >> 5 & 63) * 255 / 63)
      rgba[i * 4 + 2] = UInt8((v & 31) * 255 / 31)
    }
    guard let p = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
}

/// The toy's buzzer: the melody through the TV's speakers.
final class Tone {
  private let engine = AVAudioEngine()
  private var source: AVAudioSourceNode?
  private let melody = Melody()

  init() {
    NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      self?.begin()
    }
  }

  /// Changes of the note (when, on the console's clock in seconds, and to what; 0: silence), and
  /// how far the console has run.
  func play(_ notes: [(at: Double, hz: Double)], until: Double) {
    melody.add(notes, until: until)
    if !notes.isEmpty, !engine.isRunning { DispatchQueue.main.async { [weak self] in self?.begin() } }
  }

  func silence() { melody.silence() }

  /// Runs from the start of the game on, so the first melody is heard whole.
  func begin() {
    guard !engine.isRunning else { return }
    do {
      let s = AVAudioSession.sharedInstance()
      try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try? s.setPreferredIOBufferDuration(0.01)
      try s.setActive(true)
      if source == nil { attach() }
      engine.prepare()
      try engine.start()
    } catch {
      NSLog("Tone: \(error)") // the game goes on without sound
    }
  }

  private func attach() {
    let out = engine.outputNode.outputFormat(forBus: 0)
    let rate = out.sampleRate > 8000 ? out.sampleRate : 48000
    guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
    let node = AVAudioSourceNode(format: mono) { [melody] silent, _, count, list -> OSStatus in
      let buffers = UnsafeMutableAudioBufferListPointer(list)
      guard let first = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
      silent.pointee = ObjCBool(melody.render(first, Int(count), rate: rate))
      return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: mono)
    source = node
  }
}
