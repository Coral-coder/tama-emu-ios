import Foundation

/// The finger on the remote's pad. Going round it turns the dial, one click every 24 degrees, as
/// on the iPhone's dial. A swipe straight down through the middle opens the care: it never turns
/// the dial, and going round never counts as one.
final class PadTracker {
  struct Move: Equatable {
    /// Clicks of the dial: positive to the right (clockwise).
    var clicks = 0
    /// The finger was lifted at the end of a swipe down.
    var swipedDown = false
  }

  private let dial = DialTracker()
  // the touch, while it may still become a swipe down
  private var touching = false
  private var straight = false
  private var reached = false
  private var firstX = 0.0
  private var top = (y: 0.0, at: 0.0)
  private var lowest = 0.0
  private var held = 0

  /// The finger's place on the pad (-1...1, up is positive; 0, 0 when it is lifted) at a time in
  /// seconds.
  func move(_ x: Float, _ y: Float, at now: Double) -> Move {
    let n = dial.move(x, y)
    let x = Double(x), y = Double(y)
    guard x != 0 || y != 0 else {
      defer { end() }
      return straight && reached ? Move(swipedDown: true) : Move(clicks: held)
    }
    if !touching {
      touching = true
      straight = abs(x) < 0.55
      firstX = x
      top = (y, now)
      lowest = y
    }
    if straight {
      if y > top.y, !reached { top = (y, now) }
      lowest = min(lowest, y)
      if top.y - y >= 0.8 { reached = true }
      if abs(x - firstX) > 0.35 || (!reached && now - top.at > 0.7) || (reached && y - lowest > 0.3) || (abs(y) < 0.2 && abs(x) > 0.63) { straight = false }
    }
    // a click is held back for as long as this may be a swipe
    held += n
    guard !straight else { return Move() }
    defer { held = 0 }
    return Move(clicks: held)
  }

  /// The pad was pushed in: this touch is no swipe.
  func pressed() { straight = false }

  private func end() {
    touching = false
    straight = false
    reached = false
    held = 0
  }
}

/// The dial alone: takes the finger's place and returns the clicks.
final class DialTracker {
  private static let click = 0.42 // radians
  private var last: Double?
  private var turned = 0.0

  func move(_ x: Float, _ y: Float) -> Int {
    let x = Double(x), y = Double(y)
    // lifted, or in the middle of the pad, where a small move would be a big turn
    guard (x * x + y * y).squareRoot() > 0.4 else {
      last = nil
      turned = 0
      return 0
    }
    let a = atan2(y, x)
    guard let l = last else {
      last = a
      return 0
    }
    last = a
    var d = l - a
    if d > .pi { d -= 2 * .pi }
    if d < -.pi { d += 2 * .pi }
    // a jump is another touch, not a turn
    guard abs(d) < 1.2 else {
      turned = 0
      return 0
    }
    turned += d
    let n = Int(turned / DialTracker.click)
    turned -= Double(n) * DialTracker.click
    return n
  }
}
