import SwiftUI

/// Tama on the Apple Watch: the same native Paradise emulator as the phone, the Digital Crown as
/// the dial, ghost buttons over the screen. It is the same Tama as on the iPhone and the Apple TV:
/// it goes on here when the app is opened, and there when it is opened there.
@main
struct TamaWatchApp: App {
  @StateObject private var seat = OneSeat.shared
  @Environment(\.scenePhase) private var phase

  init() {
    PhoneLink.shared.start()
  }

  var body: some Scene {
    WindowGroup {
      GamesView()
        .environmentObject(seat)
        .onAppear { if phase == .active { seat.appear() } }
    }
    .onChange(of: phase) { p in
      switch p {
      case .active: seat.appear()
      case .background: seat.disappear()
      default: seat.rest()
      }
    }
  }
}
