import Foundation

/// The pet as the game has it now.
struct Pet: Equatable {
  var character: Int
  var stage: Int
  var hunger: Int // 0...6
  var happy: Int // 0...20
  var sick: Int
  var level: Int
  /// The game's own sitter, hired in the lab, looks after it now: all other care waits.
  var sitter = false
  var exists: Bool { character != 0 }
  var stageName: String { ["egg", "baby", "child", "teen", "adult", "senior", "6", "7"][stage & 7] }
}

/// Looking after the pet, as in the iPhone app (lib/ui/care_sheet.dart, paradise_machine.dart).
enum Care {
  static let feed: UInt32 = 1, play: UInt32 = 2, cure: UInt32 = 4, clean: UInt32 = 8, sleep: UInt32 = 16, wake: UInt32 = 32, cheer: UInt32 = 64

  /// A pet fed, played with or cured also stops looking sad (the game keeps the old face otherwise).
  static func withCheer(_ bits: UInt32) -> UInt32 { bits & (feed | play | cure) != 0 ? bits | cheer : bits }

  /// What the nanny does for this pet, looked at every 20 seconds, and what she then says (nil:
  /// she only tidied up).
  static func nanny(_ p: Pet) -> (bits: UInt32, did: String?) {
    if p.sitter { return (0, nil) }
    var bits = clean
    var did: [String] = []
    if p.sick != 0 {
      bits |= cure
      did.append("gave medicine (it was sick)")
    }
    if p.hunger <= 2 {
      bits |= feed
      did.append("fed it (hunger was \(p.hunger) of 6)")
    }
    if p.happy <= 8 {
      bits |= play
      did.append("played with it (happiness was \(p.happy) of 20)")
    }
    return did.isEmpty ? (bits, nil) : (bits | cheer, "The nanny " + did.joined(separator: ", ") + ".")
  }
}

/// How a game's pet is looked after by itself: the nanny, and what is kept up all the time.
struct CareChoice: Codable, Equatable {
  var nanny = false
  var keep: UInt32 = 0
  /// What the iPhone had set when this was chosen here: a new choice there counts again.
  var phone: UInt32 = 0
}
