import Foundation

/// The dial on the remote: a finger going round the clickpad turns it, one click of the dial every
/// 24 degrees, as on the iPhone's dial. Takes the finger's place on the pad (-1...1, up is
/// positive; 0, 0 when it is lifted) and returns the clicks: positive to the right (clockwise).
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
