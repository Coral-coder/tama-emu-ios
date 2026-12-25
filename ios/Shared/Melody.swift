import Foundation

/// The toy's melody, played in time (compiled into the iPhone's, the Watch's and the Apple TV's
/// app). The emulator says when each note begins and ends on the console's own clock, and up to
/// where it has run; the sound follows that clock sample by sample, a little behind. So the notes
/// come out evenly however the system asks for sound: in small blocks, big ones or several at once.
final class Melody {
  private struct Change {
    var at: Double // on the console's clock, in seconds
    var hz: Double // 0: silence
  }

  private let lock = NSLock()
  private var queue: [Change] = []
  private var next = 0 // the first of the queue that is still to come
  private var known = 0.0 // the console has run up to here
  private var place: Double? // and is heard here
  private var behind = 0.06 // how far behind it is played
  private var least = 0.06
  private var rested = 1.0 // silent for so long
  private var hz = 0.0
  private var level: Float = 0
  private var phase = 0.0
  var volume: Float = 0.35

  init() { queue.reserveCapacity(1024) }

  /// New changes of the note, oldest first, and how far the console has run, in seconds.
  func add(_ notes: [(at: Double, hz: Double)], until: Double) {
    lock.lock()
    defer { lock.unlock() }
    if until < known - 0.001 { forget() } // another game, or a restart
    known = until
    if next > 256 {
      queue.removeFirst(next)
      next = 0
    }
    for n in notes { queue.append(Change(at: n.at, hz: n.hz)) }
  }

  /// Nothing more to play.
  func silence() {
    lock.lock()
    forget()
    lock.unlock()
  }

  private func forget() {
    queue.removeAll(keepingCapacity: true)
    next = 0
    hz = 0
    place = nil
    rested = 1
  }

  /// The next samples. Returns whether they are all silent.
  func render(_ out: UnsafeMutablePointer<Float>, _ frames: Int, rate: Double) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let span = Double(frames) / rate
    least = max(least, 0.06 + span * 1.5)
    behind = max(behind, least)
    let target = known - behind
    var at = place ?? target
    var pace = 1.0
    if next >= queue.count, hz <= 20, rested > 0.3 {
      // between melodies: straight to where it belongs
      if rested - span <= 0.3 { behind = max(least, behind - 0.02) }
      at = target
    } else if abs(target - at) > 1 {
      at = target // the console's clock was moved on
    } else {
      // within a melody it is only led there, too slowly to be heard
      pace += max(-0.01, min(0.01, (target - at) * 0.1))
    }
    let step = pace / rate
    var heard = false
    var held = 0
    for i in 0..<frames {
      while next < queue.count, queue[next].at <= at {
        hz = queue[next].hz
        next += 1
      }
      // what is not known yet is waited for: the note goes on
      if at < known { at += step } else { held += 1 }
      let on = hz > 20
      level += ((on ? volume : 0) - level) * 0.01 // a short ramp, so it does not click
      if on {
        phase += hz / rate
        if phase >= 1 { phase -= 1 }
      }
      if level < 0.0005, !on { level = 0 } else { heard = true }
      out[i] = (phase < 0.5 ? 1 : -1) * level * 0.5
    }
    if hz > 20 || next < queue.count { rested = 0 } else { rested += span }
    if held > 0, rested <= 0.3 { behind = min(0.5, behind + Double(held) / rate) }
    place = at
    return !heard
  }
}
