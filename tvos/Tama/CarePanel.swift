import UIKit

/// The iPhone app's Care sheet (lib/ui/care_sheet.dart) over the game: how the pet is, care at a
/// press, the nanny, and what is kept up by itself. Opened with a swipe down on the remote, closed
/// with Back.
final class CarePanel: UIView {
  private let pet: () -> Pet?
  private let look: (UInt32) -> Bool
  private let changed: (CareChoice) -> Void
  private var choice: CareChoice {
    didSet {
      changed(choice)
      showChoice()
    }
  }

  private let state = UILabel()
  private let note = UILabel()
  private let about = UILabel()
  private let nannyDoes = "She feeds, plays, cures and cleans when it is needed, and tells you what she did."
  private var switches: [(button: UIButton, title: String, on: (CareChoice) -> Bool)] = []
  private var nanny: UIButton?
  private var tick: Timer?

  init(choice: CareChoice, pet: @escaping () -> Pet?, look: @escaping (UInt32) -> Bool, changed: @escaping (CareChoice) -> Void) {
    self.choice = choice
    self.pet = pet
    self.look = look
    self.changed = changed
    super.init(frame: .zero)
    backgroundColor = UIColor.black.withAlphaComponent(0.6)

    let title = text(48, .bold)
    title.text = "Care"
    state.font = .systemFont(ofSize: 30)
    state.textColor = .white
    state.numberOfLines = 0
    note.font = .systemFont(ofSize: 28)
    note.textColor = UIColor.white.withAlphaComponent(0.6)
    note.text = " "

    let rows = UIStackView(arrangedSubviews: [
      title, state,
      row([press("Feed", Care.feed, "Fed: full."), press("Play", Care.play, "Played: happy."), press("Cure", Care.cure, "Medicine given.")]),
      row([press("Clean", Care.clean, "Cleaned up."), press("Sleep", Care.sleep, "Sleeping (on the field view)."), press("Wake", Care.wake, "Awake.")]),
      note,
    ])
    rows.axis = .vertical
    rows.spacing = 18
    rows.translatesAutoresizingMaskIntoConstraints = false
    let n = choose("Nanny", { $0.nanny }) { $0.nanny.toggle() }
    nanny = n
    rows.addArrangedSubview(n)
    about.font = .systemFont(ofSize: 24)
    about.numberOfLines = 0
    about.textColor = UIColor.white.withAlphaComponent(0.6)
    about.text = nannyDoes
    rows.addArrangedSubview(about)
    for (name, bit) in [("Keep fed", Care.feed), ("Keep happy", Care.play), ("Keep healthy", Care.cure), ("Keep clean", Care.clean)] {
      rows.addArrangedSubview(choose(name, { $0.keep & bit != 0 }) { $0.keep ^= bit })
    }

    let box = UIView()
    box.backgroundColor = UIColor(white: 0.11, alpha: 0.96)
    box.layer.cornerRadius = 32
    box.translatesAutoresizingMaskIntoConstraints = false
    addSubview(box)
    box.addSubview(rows)
    NSLayoutConstraint.activate([
      box.centerXAnchor.constraint(equalTo: centerXAnchor), box.centerYAnchor.constraint(equalTo: centerYAnchor),
      box.widthAnchor.constraint(equalToConstant: 1000),
      rows.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 60), rows.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -60),
      rows.topAnchor.constraint(equalTo: box.topAnchor, constant: 36), rows.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -36),
    ])
    showChoice()
    showPet()
  }

  required init?(coder: NSCoder) { nil }

  override var preferredFocusEnvironments: [UIFocusEnvironment] { [nanny].compactMap { $0 } }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    tick?.invalidate()
    tick = superview == nil ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.showPet() }
  }

  // ---- the rows ----

  private func text(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UILabel {
    let l = UILabel()
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = .white
    l.numberOfLines = 0
    return l
  }

  private func row(_ v: [UIView]) -> UIStackView {
    let s = UIStackView(arrangedSubviews: v)
    s.spacing = 24
    s.distribution = .fillEqually
    return s
  }

  private func button(_ title: String, _ action: @escaping () -> Void) -> UIButton {
    let b = UIButton(type: .system)
    b.setTitle(title, for: .normal)
    b.titleLabel?.font = .systemFont(ofSize: 30, weight: .semibold)
    b.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
    b.heightAnchor.constraint(equalToConstant: 66).isActive = true
    return b
  }

  private func press(_ title: String, _ what: UInt32, _ done: String) -> UIButton {
    button(title) { [weak self] in
      guard let self = self else { return }
      let sitter = self.pet()?.sitter ?? false
      self.note.text = !self.look(what) ? "No pet in this game yet." : sitter && what & (Care.sleep | Care.wake) == 0 ? "The sitter is looking after it." : done
      self.showPet()
    }
  }

  private func choose(_ title: String, _ on: @escaping (CareChoice) -> Bool, _ change: @escaping (inout CareChoice) -> Void) -> UIButton {
    let b = button(title) { [weak self] in
      guard let self = self else { return }
      var c = self.choice
      change(&c)
      self.choice = c
    }
    switches.append((b, title, on))
    return b
  }

  private func showChoice() {
    for s in switches { s.button.setTitle(s.title + (s.on(choice) ? ": On" : ": Off"), for: .normal) }
  }

  private func showPet() {
    guard let p = pet() else {
      state.text = "No pet found in this game yet (it appears once one has hatched)."
      return
    }
    state.text = "Hunger \(p.hunger) / 6     Happiness \(p.happy) / 20     \(p.sitter ? "With the sitter" : p.sick == 0 ? "Well" : "Sick")\nStage: \(p.stageName) · character \(String(format: "%04X", p.character)) · planet level \(p.level)"
    about.text = p.sitter ? "The sitter is here. The nanny and all that is kept up wait until the sitter leaves." : nannyDoes
  }
}

/// What the nanny did, for a few seconds at the bottom of the screen.
final class Saying: UILabel {
  private var turn = 0

  init() {
    super.init(frame: .zero)
    font = .systemFont(ofSize: 34, weight: .semibold)
    textColor = .white
    textAlignment = .center
    numberOfLines = 0
    backgroundColor = UIColor.black.withAlphaComponent(0.75)
    layer.cornerRadius = 20
    layer.masksToBounds = true
    isHidden = true
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: CGSize {
    let s = super.intrinsicContentSize
    return CGSize(width: s.width + 60, height: s.height + 28)
  }

  func say(_ s: String) {
    text = s
    isHidden = false
    turn += 1
    let mine = turn
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in if self?.turn == mine { self?.isHidden = true } }
  }

  func quiet() {
    turn += 1
    isHidden = true
  }
}
