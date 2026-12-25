import Foundation
import WatchKit

/// The Tama on the Watch: the same one as on the iPhone and the Apple TV (ios/Shared/TamaSeat.swift
/// says how it changes hands), for the views to look at.
final class OneSeat: ObservableObject {
  static let shared = OneSeat()

  @Published private(set) var stage: TamaSeat.Stage = .empty
  @Published private(set) var note: String?
  @Published private(set) var game: String?
  @Published private(set) var games: [CloudTama.Record] = []

  let box: RelayBox
  private let seat: TamaSeat
  private var active = false

  private init() {
    let home = HomeBox()
    var news: () -> Void = {}
    box = RelayBox(sky: SkyBox(changed: { news() }), home: home)
    seat = TamaSeat(cloud: CloudTama(me: home.me, name: "Apple Watch", box: box, memory: home), player: Console.shared, files: WatchLibrary.shared, bold: false)
    news = { [weak self] in self?.changed() }
    box.onNews = { [weak self] in self?.changed() }
    seat.onChange = { [weak self] in self?.show() }
    Console.shared.onSaved = { [weak self] in self?.seat.saved() }
    Console.shared.onStopped = { [weak self] in self?.seat.broke("The console stopped.") }
    show()
  }

  private func show() {
    stage = seat.stage
    note = seat.note
    game = seat.game
    games = seat.list
  }

  private func changed() {
    seat.changed()
    show()
  }

  func open(_ id: String) { seat.open(id) }
  func leave() { seat.leave() }
  func romCame(_ id: String) { seat.romCame(id) }

  /// On screen: the Tama goes on here, unless another device has it on its screen just now.
  func appear() {
    if active { return }
    active = true
    seat.cloud.look()
    seat.changed() // it may be on another device by now
    if case .playing = seat.stage {
      seat.rested()
      Console.shared.resume()
    } else {
      seat.appear()
    }
  }

  /// The wrist went down: the game rests, its save is out.
  func rest() {
    guard active else { return }
    active = false
    Console.shared.rest()
  }

  /// The app is left: the game is free for the other devices.
  func disappear() {
    active = false
    ProcessInfo.processInfo.performExpiringActivity(withReason: "tama.save") { over in
      if !over { Thread.sleep(forTimeInterval: 3) } // the save is on its way
    }
    seat.disappear()
  }
}
