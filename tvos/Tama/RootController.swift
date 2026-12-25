import CoreImage
import GameController
import UIKit

/// The one screen of the app: the code for the iPhone, the list of games, or the game.
///
/// The remote in the game: the pad's left edge, middle and right edge are A, B and C; a finger
/// going round the pad turns the dial (its upper and lower edge turn it one click); Play/Pause
/// pushes the dial in; a swipe straight down opens the care (the nanny); Back gives the Tama back
/// and shows the games.
final class RootController: UIViewController {
  private let store = TamaStore()
  private let emulator = Emulator()
  private lazy var session = TamaSession(store: store, player: emulator)
  private lazy var server = PhoneServer(store.pairing())
  private let pad = PadTracker()
  private var page: UIView?
  private var first: UIView? // the game at the top of the list
  private var shown = ""
  private let game = GameView()
  private var care: CarePanel?
  private let saying = Saying()
  private var closing = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    session.onChange = { [weak self] in self?.show() }
    emulator.onPicture = { [weak self] im in self?.game.picture = im }
    emulator.onSaved = { [weak self] in self?.session.saved() }
    emulator.onNanny = { [weak self] did in self?.saying.say(did) }
    emulator.onStopped = { [weak self] in self?.session.broke("The console stopped.") }
    server.onReady = { [weak self] in self?.show() }
    server.onConnected = { [weak self] send in self?.session.phoneConnected(send) }
    server.onMessage = { [weak self] m in self?.session.phoneSaid(m) }
    server.onGone = { [weak self] in self?.session.phoneGone() }
    NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
      if let c = n.object as? GCController { self?.follow(c) }
    }
    GCController.controllers().forEach(follow)
    show()
  }

  // ---- the app comes and goes ----

  private var awake: Timer?

  /// No screen saver while Tama is open. Said again every half a minute: some tvOS versions are
  /// known to forget it.
  func keepAwake(_ on: Bool) {
    awake?.invalidate()
    awake = nil
    UIApplication.shared.isIdleTimerDisabled = on
    guard on else { return }
    awake = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
      UIApplication.shared.isIdleTimerDisabled = false
      UIApplication.shared.isIdleTimerDisabled = true
    }
  }

  func open() {
    loadViewIfNeeded()
    closing += 1
    server.start()
    session.open()
    show()
  }

  /// The Tama goes back to the iPhone before the TV app sleeps.
  func close() {
    closing += 1
    let mine = closing
    var task = UIBackgroundTaskIdentifier.invalid
    let finish = { [weak self] in
      guard task != .invalid else { return }
      if let self = self, self.closing == mine { self.server.stop() }
      UIApplication.shared.endBackgroundTask(task)
      task = .invalid
    }
    task = UIApplication.shared.beginBackgroundTask(withName: "tama.home") { finish() }
    session.close { DispatchQueue.main.async { finish() } }
    // no answer: the save stays remembered here and goes over next time
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish() }
  }

  // ---- what is on the screen ----

  private func show() {
    guard isViewLoaded else { return }
    if !inGame {
      closeCare()
      saying.quiet()
    }
    let what: String
    switch session.stage {
    case .playing(let id): what = "play " + id
    case .fetching(let name): what = "fetch \(name) \(session.note ?? "")"
    case .games: what = "games \(session.games.map { $0.id + $0.name }) \(session.note ?? "")"
    case .waiting: what = "wait \(session.connected) \(server.port) \(PhoneServer.address()) \(session.note ?? "")"
    }
    guard what != shown else { return }
    shown = what
    let new: UIView
    first = nil
    switch session.stage {
    case .playing(let id):
      game.picture = nil
      new = game
      if let s = store.stay(id) { emulator.care = store.care(id, phone: s.care) }
    case .fetching(let name):
      let v = stack([label(name, 64, .bold), label(session.note ?? "On its way from your iPhone", 34)])
      if session.note == nil {
        let w = UIActivityIndicatorView(style: .large)
        w.startAnimating()
        v.addArrangedSubview(w)
      }
      new = v
    case .games:
      var rows: [UIView] = session.games.map { g in
        let b = UIButton(type: .system)
        b.setTitle(g.name, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 40, weight: .semibold)
        b.addAction(UIAction { [weak self] _ in self?.session.play(g.id) }, for: .primaryActionTriggered)
        b.widthAnchor.constraint(equalToConstant: 760).isActive = true
        return b
      }
      first = rows.first
      if let n = session.note { rows.insert(label(n, 34), at: 0) }
      let list = stack(rows)
      let scroll = UIScrollView()
      list.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(list)
      scroll.clipsToBounds = false
      let middle = list.centerYAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerYAnchor)
      middle.priority = .defaultLow // a long list starts at the top instead and scrolls
      NSLayoutConstraint.activate([
        list.topAnchor.constraint(greaterThanOrEqualTo: scroll.contentLayoutGuide.topAnchor, constant: 60),
        list.bottomAnchor.constraint(lessThanOrEqualTo: scroll.contentLayoutGuide.bottomAnchor, constant: -60),
        list.centerXAnchor.constraint(equalTo: scroll.contentLayoutGuide.centerXAnchor),
        scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        scroll.contentLayoutGuide.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor),
        middle,
      ])
      new = scroll
    case .waiting:
      if session.connected {
        new = stack([label("Tama", 64, .bold), label(session.note ?? "Start a game in Tama on your iPhone first.", 34)])
      } else {
        let v = stack([label("Tama", 64, .bold), label(session.note ?? "Scan this with your iPhone's camera, or open Tama on it if you did before.", 34)])
        if let im = code() {
          let q = UIImageView(image: im)
          q.layer.magnificationFilter = .nearest
          q.widthAnchor.constraint(equalToConstant: 460).isActive = true
          q.heightAnchor.constraint(equalToConstant: 460).isActive = true
          v.addArrangedSubview(q)
        }
        new = v
      }
    }
    page?.removeFromSuperview()
    page = new
    new.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(new)
    if new is UIStackView {
      NSLayoutConstraint.activate([
        new.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        new.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        new.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor),
      ])
    } else {
      NSLayoutConstraint.activate([
        new.leadingAnchor.constraint(equalTo: view.leadingAnchor), new.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        new.topAnchor.constraint(equalTo: view.topAnchor), new.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      ])
    }
    saying.removeFromSuperview()
    saying.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(saying)
    NSLayoutConstraint.activate([
      saying.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      saying.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      saying.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor),
    ])
    // laid out first: a view without a size cannot take the focus
    view.layoutIfNeeded()
    setNeedsFocusUpdate()
    updateFocusIfNeeded()
    #if DEBUG
      // the checks have a remote without a pad to swipe on
      if inGame, UserDefaults.standard.bool(forKey: "care") { openCare() }
    #endif
  }

  override var preferredFocusEnvironments: [UIFocusEnvironment] { ([care, first, page] as [UIView?]).compactMap { $0 } }

  private func label(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UILabel {
    let l = UILabel()
    l.text = s
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = .white
    l.textAlignment = .center
    l.numberOfLines = 0
    return l
  }

  private func stack(_ v: [UIView]) -> UIStackView {
    let s = UIStackView(arrangedSubviews: v)
    s.axis = .vertical
    s.alignment = .center
    s.spacing = 36
    return s
  }

  /// The code the iPhone's camera reads.
  private func code() -> UIImage? {
    var p = server.pairing
    p.host = PhoneServer.address()
    p.port = server.port
    guard let u = p.url, let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    f.setValue(Data(u.absoluteString.utf8), forKey: "inputMessage")
    f.setValue("M", forKey: "inputCorrectionLevel")
    guard let o = f.outputImage, let im = CIContext().createCGImage(o, from: o.extent) else { return nil }
    // a white edge, which cameras need around a code
    let n = CGFloat(im.width) + 8
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: n, height: n), format: format).image { c in
      UIColor.white.setFill()
      c.fill(CGRect(x: 0, y: 0, width: n, height: n))
      UIImage(cgImage: im).draw(in: CGRect(x: 4, y: 4, width: n - 8, height: n - 8))
    }
  }

  // ---- the care ----

  private func openCare() {
    guard care == nil, case .playing(let id) = session.stage else { return }
    emulator.releaseAll()
    mine.removeAll()
    let phone = store.stay(id)?.care ?? 0
    let p = CarePanel(choice: emulator.care, pet: { [emulator] in emulator.pet() }, look: { [emulator] in emulator.look(after: $0) }) { [weak self] c in
      var c = c
      c.phone = phone
      self?.emulator.care = c
      self?.store.setCare(id, c)
    }
    care = p
    game.covered = true
    p.frame = view.bounds
    p.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(p)
    view.layoutIfNeeded()
    setNeedsFocusUpdate()
    updateFocusIfNeeded()
  }

  private func closeCare() {
    guard let p = care else { return }
    care = nil
    game.covered = false
    p.removeFromSuperview()
    setNeedsFocusUpdate()
    updateFocusIfNeeded()
  }

  // ---- the remote ----

  private var inGame: Bool {
    if case .playing = session.stage { return true }
    return false
  }

  private var fetching: Bool {
    if case .fetching = session.stage { return true }
    return false
  }

  private static let keys: [UIPress.PressType: UInt32] = [
    .leftArrow: Emulator.pinA, .select: Emulator.pinB, .rightArrow: Emulator.pinC, .playPause: Emulator.pinWheel,
  ]

  /// Presses begun here, so that the end of one never does something on the next screen.
  private var mine: Set<UIPress> = []

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    var others = presses
    pad.pressed()
    for p in presses {
      if care != nil {
        // the panel's buttons have the presses; Back closes it
        if p.type != .menu { continue }
      } else if inGame {
        if let pin = RootController.keys[p.type] {
          emulator.press(pin)
        } else if p.type == .upArrow {
          emulator.turn(-1)
        } else if p.type == .downArrow {
          emulator.turn(1)
        } else if p.type != .menu {
          continue
        }
      } else if !(fetching && p.type == .menu) {
        continue
      }
      mine.insert(p)
      others.remove(p)
    }
    if !others.isEmpty { super.pressesBegan(others, with: event) }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let others = lift(presses, back: true)
    if !others.isEmpty { super.pressesEnded(others, with: event) }
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    let others = lift(presses, back: false)
    if !others.isEmpty { super.pressesCancelled(others, with: event) }
  }

  private func lift(_ presses: Set<UIPress>, back: Bool) -> Set<UIPress> {
    var others = presses
    for p in presses where mine.contains(p) {
      mine.remove(p)
      others.remove(p)
      if let pin = RootController.keys[p.type] { emulator.release(pin) }
      if p.type == .menu, back { if care != nil { closeCare() } else { session.leave() } }
    }
    return others
  }

  private func follow(_ c: GCController) {
    guard let remote = c.microGamepad else { return }
    remote.reportsAbsoluteDpadValues = true
    remote.dpad.valueChangedHandler = { [weak self] _, x, y in
      guard let self = self else { return }
      let m = self.pad.move(x, y, at: ProcessInfo.processInfo.systemUptime)
      guard self.inGame, self.care == nil else { return }
      if m.swipedDown { self.openCare() } else { self.emulator.turn(m.clicks) }
    }
  }
}

/// The Paradise's screen, as large as the TV takes it in whole pixels.
final class GameView: UIView {
  private let screen = CALayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    screen.magnificationFilter = .nearest
    screen.contentsGravity = .resize
    layer.addSublayer(screen)
  }

  required init?(coder: NSCoder) { nil }

  /// The care is open over it.
  var covered = false

  override var canBecomeFocused: Bool { !covered }

  var picture: CGImage? {
    didSet {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      screen.contents = picture
      if picture?.width != oldValue?.width { place() }
      CATransaction.commit()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    place()
    CATransaction.commit()
  }

  private func place() {
    let w = CGFloat(picture?.width ?? 128), h = CGFloat(picture?.height ?? 128)
    // 1080 points high: 8 for each of the 128 lines (16 pixels on a 4K TV)
    let k = max(1, min(bounds.width / w, bounds.height / h).rounded(.down))
    screen.frame = CGRect(x: ((bounds.width - w * k) / 2).rounded(), y: ((bounds.height - h * k) / 2).rounded(), width: w * k, height: h * k)
  }
}
