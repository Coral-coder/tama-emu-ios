import SwiftUI

/// The games; tap one to play it here. The last one goes on by itself.
struct GamesView: View {
  @EnvironmentObject var seat: OneSeat

  private var path: Binding<[String]> {
    Binding(get: { seat.game.map { [$0] } ?? [] }, set: { p in if let id = p.last { seat.open(id) } else { seat.leave() } })
  }

  var body: some View {
    NavigationStack(path: path) {
      List {
        if let n = seat.note { Text(n).font(.footnote) }
        if seat.games.isEmpty {
          Text("Play a game on your iPhone: your Tama is here too then.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        ForEach(seat.games, id: \.id) { g in
          NavigationLink(value: g.id) { Text(g.name) }
        }
      }
      .navigationTitle("Tama")
      .navigationDestination(for: String.self) { _ in
        switch seat.stage {
        case .playing: GameView()
        case .coming(let name, let from): Waiting(name: name, why: "On its way from your \(from)")
        case .rom(let name): Waiting(name: name, why: "The game is on its way from your iPhone. Open Tama there if it takes long.")
        default: Color.black
        }
      }
    }
  }
}

struct Waiting: View {
  let name: String
  let why: String

  var body: some View {
    VStack(spacing: 8) {
      Text(name).font(.headline)
      Text(why).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
      ProgressView()
    }
  }
}

/// The game, full screen: the picture, ghost A / B / C and push buttons over it, the crown as the dial.
struct GameView: View {
  @ObservedObject var console = Console.shared
  @State private var crown: Double = 500
  @State private var lastCrown: Double = 500
  @State private var showKeys = true
  @State private var showMenu = false
  @State private var note = ""

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .bottom) {
        Color.black
        if let im = console.image {
          Image(decorative: im, scale: 1)
            .resizable()
            .interpolation(.none)
            .aspectRatio(1, contentMode: .fit)
            .frame(width: geo.size.width, height: geo.size.height)
        } else {
          ProgressView()
        }
        VStack {
          HStack {
            Spacer()
            Button { Console.shared.releaseAll(); showMenu = true } label: {
              Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).frame(width: 30, height: 22)
                .background(Capsule().fill(Color.white.opacity(0.22)))
            }
            .buttonStyle(.plain)
            .padding(.top, 4).padding(.trailing, 6)
          }
          Spacer()
        }
        if showMenu {
          ScrollView {
            VStack(spacing: 6) {
              MenuRow(title: "Feed") { note = console.care(1 | 64) ? (console.sitter ? "The sitter is here" : "Fed") : "No pet yet" }
              MenuRow(title: "Play") { note = console.care(2 | 64) ? (console.sitter ? "The sitter is here" : "Happy") : "No pet yet" }
              MenuRow(title: "Cure") { note = console.care(4 | 64) ? (console.sitter ? "The sitter is here" : "Cured") : "No pet yet" }
              MenuRow(title: "Clean") { note = console.care(8) ? (console.sitter ? "The sitter is here" : "Clean") : "No pet yet" }
              MenuRow(title: "Sleep") { note = console.care(16) ? "Sleeping" : "No pet yet"; console.turn(true) }
              MenuRow(title: "Reset button") { console.reset(); showMenu = false }
              MenuRow(title: showKeys ? "Hide buttons" : "Show buttons") { showKeys.toggle(); showMenu = false }
              MenuRow(title: "Back to the game") { showMenu = false }
              if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(8)
          }
          .background(Color.black.opacity(0.85))
          .zIndex(2)
        }
        if showKeys && !showMenu {
          HStack(spacing: 6) {
            GhostKey(label: "A", pin: Console.pinA)
            GhostKey(label: "B", pin: Console.pinB)
            GhostKey(label: "C", pin: Console.pinC)
            GhostKey(label: "●", pin: Console.pinWheel)
          }
          .padding(.bottom, 2)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture(count: 2) { showKeys.toggle() }
    }
    .ignoresSafeArea()
    .focusable()
    .digitalCrownRotation($crown, from: 0, through: 1000, by: 1, sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: true)
    .onChange(of: crown) { v in
      // one wheel step per crown detent (the value wraps around 0 / 1000)
      var d = v - lastCrown
      if d > 500 { d -= 1000 }
      if d < -500 { d += 1000 }
      let steps = Int(d.rounded())
      guard steps != 0 else { return }
      lastCrown = v
      for _ in 0..<min(abs(steps), 8) { console.turn(steps > 0) }
    }
    .navigationBarBackButtonHidden(false)
  }
}

/// A see-through button over the screen; held while the finger is down.
struct GhostKey: View {
  let label: String
  let pin: UInt32
  @State private var down = false

  var body: some View {
    Text(label)
      .font(.system(size: 15, weight: .bold, design: .rounded))
      .frame(width: 36, height: 36)
      .background(Circle().fill(Color.white.opacity(down ? 0.55 : 0.22)))
      .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
      .foregroundStyle(.white)
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { _ in
            if !down {
              down = true
              Console.shared.press(pin)
            }
          }
          .onEnded { _ in
            down = false
            Console.shared.release(pin)
          }
      )
      .onDisappear {
        if down { Console.shared.release(pin); down = false }
      }
  }
}

/// A row of the in-game menu.
struct MenuRow: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.18)))
    }
    .buttonStyle(.plain)
  }
}
