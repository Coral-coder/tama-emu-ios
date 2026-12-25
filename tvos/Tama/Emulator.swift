import AVFoundation
import UIKit

/// The running Paradise: the native core (the iPhone's and the Watch's), paced to real time on a
/// thread of its own.
final class Emulator: TamaPlayer {
  static let pinA: UInt32 = 0x09, pinB: UInt32 = 0x0B, pinC: UInt32 = 0x0A, pinWheel: UInt32 = 0x08

  /// Called on the main queue: a new picture; the game wrote its save; the console stopped.
  var onPicture: ((CGImage) -> Void)?
  var onSaved: (() -> Void)?
  var onStopped: (() -> Void)?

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

  func start(_ s: Stay, dump: URL, save: URL) -> String? {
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
    // a pet kept fed, happy or healthy also stops looking sad (as on the iPhone)
    tama_auto_care(t, s.care & 7 != 0 ? s.care | 64 : s.care)
    core.lock()
    self.t = t
    core.unlock()
    run += 1
    looping = true
    asleep = false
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

  private func keys(_ f: (OpaquePointer) -> Void) {
    core.lock()
    if let t = t { f(t) }
    core.unlock()
    if asleep { wake.signal() } // a key cuts the sleeping console's pause short
  }

  // ---- the thread ----

  private func loop(_ mine: Int) {
    var last = ProcessInfo.processInfo.systemUptime
    var due = 0.0 // cycles to run
    var owed = 0.0 // seconds the clock still has to skip
    var lastSave = last
    var offset: Double? // this device's clock minus the console's, in seconds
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
      // the melody: each change of the note is stamped with the console's clock, which is tied to
      // this device's by a line that follows slowly; it plays a little later, but evenly
      let n = Int(tama_note_events(t, noteAt, noteHz, 64))
      let off = now - Double(tama_clock(t)) / cps
      if let o = offset, abs(off - o) < 0.25 { offset = o + (off - o) * 0.05 } else { offset = off }
      var notes: [(at: Double, hz: Double)] = []
      for i in 0..<n { notes.append((Double(noteAt[i]) / cps + offset! + 0.09, Double(noteHz[i]))) }
      asleep = tama_idle_seconds(t) > 0
      let stopped = tama_running(t) == 0
      var wrote = false
      if now - lastSave > 2 {
        lastSave = now
        wrote = tama_write_save(t) == 1
      }
      core.unlock()

      if !notes.isEmpty { tone.play(notes) }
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

/// The toy's buzzer: a square wave whose changes are made at their very sample.
final class Tone {
  private let engine = AVAudioEngine()
  private var source: AVAudioSourceNode?
  private let lock = NSLock()
  private var queue: [(at: Double, hz: Double)] = []
  private var hz = 0.0
  private var level: Float = 0
  private var phase = 0.0
  private var rate = 48000.0
  private let volume: Float = 0.35

  init() {
    NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      self?.begin()
    }
  }

  /// Changes of the note to come: when (on the system's uptime clock) and to what (0: silence).
  func play(_ notes: [(at: Double, hz: Double)]) {
    lock.lock()
    queue.append(contentsOf: notes)
    if queue.count > 128 { queue.removeFirst(queue.count - 128) }
    lock.unlock()
    if !engine.isRunning { DispatchQueue.main.async { [weak self] in self?.begin() } }
  }

  func silence() {
    lock.lock()
    queue.removeAll()
    hz = 0
    lock.unlock()
  }

  private func begin() {
    guard !engine.isRunning else { return }
    do {
      let s = AVAudioSession.sharedInstance()
      try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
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
    rate = out.sampleRate > 8000 ? out.sampleRate : 48000
    guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
    let node = AVAudioSourceNode(format: mono) { [weak self] _, _, count, list -> OSStatus in
      guard let self = self else { return noErr }
      let t0 = ProcessInfo.processInfo.systemUptime
      let frames = Int(count)
      self.lock.lock()
      var due: [(frame: Int, hz: Double)] = []
      while let e = self.queue.first, e.at < t0 + Double(frames) / self.rate {
        due.append((max(0, Int((e.at - t0) * self.rate)), e.hz))
        self.queue.removeFirst()
      }
      var f = self.hz
      if let l = due.last { self.hz = l.hz }
      self.lock.unlock()
      var next = 0
      let buffers = UnsafeMutableAudioBufferListPointer(list)
      for i in 0..<frames {
        while next < due.count, due[next].frame <= i {
          f = due[next].hz
          next += 1
        }
        let on = f > 20
        self.level += ((on ? self.volume : 0) - self.level) * 0.01 // a short ramp, so it does not click
        if on {
          self.phase += f / self.rate
          if self.phase >= 1 { self.phase -= 1 }
        }
        let v: Float = (self.phase < 0.5 ? 1 : -1) * self.level * 0.5
        for b in buffers { b.mData?.assumingMemoryBound(to: Float.self)[i] = v }
      }
      return noErr
    }
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: mono)
    source = node
  }
}
