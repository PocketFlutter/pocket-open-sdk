import Foundation
import UIKit

internal struct PocketNativeControlState {
  var connected = true
  var paused = false
  var bridgeGeneration: Int64 = 0
  var helpOpen = false
  var helpPage = 0
  var statusMessage: String?
  var phoneSpec: [String: Any]?

  static func from(_ value: Any?, previous: PocketNativeControlState) -> PocketNativeControlState {
    guard let map = value as? [String: Any] else { return previous }
    var next = previous
    if let connected = map["connected"] as? Bool { next.connected = connected }
    if let paused = map["paused"] as? Bool { next.paused = paused }
    if let generation = map["bridgeGeneration"] as? NSNumber {
      next.bridgeGeneration = generation.int64Value
    }
    if let helpOpen = map["helpOpen"] as? Bool { next.helpOpen = helpOpen }
    if let helpPage = map["helpPage"] as? NSNumber {
      next.helpPage = min(max(helpPage.intValue, 0), 4)
    }
    if map.keys.contains("statusMessage") {
      next.statusMessage = map["statusMessage"] as? String
    }
    if map.keys.contains("phoneSpec") {
      next.phoneSpec = map["phoneSpec"] as? [String: Any]
    }
    return next
  }

  func specString(_ key: String, fallback: String) -> String {
    if let value = phoneSpec?[key] as? String, !value.isEmpty {
      return value
    }
    return fallback
  }

  func specActions() -> [(id: String, label: String)] {
    if let raw = phoneSpec?["actions"] as? [[String: Any]], !raw.isEmpty {
      return raw.compactMap { item in
        guard let id = item["id"] as? String, !id.isEmpty else { return nil }
        let label = (item["label"] as? String) ?? id
        return (id: id, label: label)
      }
    }
    return [
      (id: paused ? "resume" : "pause", label: paused ? "Resume" : "Pause"),
      (id: "help", label: "Help"),
      (id: "back", label: "Back"),
      (id: "end", label: "End"),
    ]
  }
}

internal func pocketColorFromHex(_ raw: String?) -> UIColor? {
  guard let raw else { return nil }
  let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    .replacingOccurrences(of: "#", with: "")
  guard cleaned.count == 6 || cleaned.count == 8,
        let value = UInt64(cleaned, radix: 16)
  else { return nil }
  if cleaned.count == 6 {
    return UIColor(
      red: CGFloat((value >> 16) & 0xff) / 255,
      green: CGFloat((value >> 8) & 0xff) / 255,
      blue: CGFloat(value & 0xff) / 255,
      alpha: 1
    )
  }
  return UIColor(
    alpha: CGFloat((value >> 24) & 0xff) / 255,
    red: CGFloat((value >> 16) & 0xff) / 255,
    green: CGFloat((value >> 8) & 0xff) / 255,
    blue: CGFloat(value & 0xff) / 255
  )
}

private extension UIColor {
  convenience init(alpha: CGFloat, red: CGFloat, green: CGFloat, blue: CGFloat) {
    self.init(red: red, green: green, blue: blue, alpha: alpha)
  }
}

/// Phone-side controller presented while Flutter renders on an external scene.
internal final class PocketDynamicTouchpadController: UIViewController {
  var onStop: (() -> Void)?
  var onTouch: (([String: Any]) -> Void)?
  var onAction: ((String, Int64) -> Void)?

  private var controlState: PocketNativeControlState
  private var actionSequence: Int64 = 0
  private weak var surface: PocketDynamicTouchpadSurfaceView?
  private let backgroundGradient = CAGradientLayer()
  private let titleLabel = UILabel()
  private let statusLabel = UILabel()
  private let statusGradient = CAGradientLayer()
  private let actionBar = UIStackView()
  private var actionIds: [String] = []

  init(controlState: PocketNativeControlState) {
    self.controlState = controlState
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  override func loadView() {
    let rootView = UIView()
    rootView.backgroundColor = UIColor(red: 17 / 255, green: 2 / 255, blue: 43 / 255, alpha: 1)
    backgroundGradient.colors = [
      UIColor(red: 24 / 255, green: 6 / 255, blue: 56 / 255, alpha: 1).cgColor,
      UIColor(red: 13 / 255, green: 10 / 255, blue: 32 / 255, alpha: 1).cgColor,
    ]
    backgroundGradient.startPoint = CGPoint(x: 0.2, y: 0)
    backgroundGradient.endPoint = CGPoint(x: 0.8, y: 1)
    rootView.layer.insertSublayer(backgroundGradient, at: 0)

    let header = UIView()
    header.translatesAutoresizingMaskIntoConstraints = false
    rootView.addSubview(header)

    let backButton = UIButton(type: .system)
    backButton.translatesAutoresizingMaskIntoConstraints = false
    backButton.setImage(
      UIImage(
        systemName: "chevron.backward",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
      ),
      for: .normal
    )
    backButton.tintColor = .white
    backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
    rootView.addSubview(backButton)

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = UIFont.systemFont(ofSize: 18, weight: .bold)
    titleLabel.textColor = .white
    titleLabel.textAlignment = .center
    header.addSubview(titleLabel)

    let helpButton = UIButton(type: .system)
    helpButton.translatesAutoresizingMaskIntoConstraints = false
    helpButton.setImage(UIImage(systemName: "questionmark.circle"), for: .normal)
    helpButton.tintColor = .white
    helpButton.addTarget(self, action: #selector(helpTapped), for: .touchUpInside)
    header.addSubview(helpButton)

    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
    statusLabel.textAlignment = .center
    statusLabel.layer.cornerRadius = 8
    statusLabel.clipsToBounds = true
    statusGradient.colors = [
      UIColor.clear.cgColor,
      UIColor(red: 89 / 255, green: 9 / 255, blue: 235 / 255, alpha: 0.22).cgColor,
      UIColor.clear.cgColor,
    ]
    statusGradient.startPoint = CGPoint(x: 0, y: 0.5)
    statusGradient.endPoint = CGPoint(x: 1, y: 0.5)
    statusLabel.layer.insertSublayer(statusGradient, at: 0)
    rootView.addSubview(statusLabel)

    let touchpad = PocketDynamicTouchpadSurfaceView()
    touchpad.translatesAutoresizingMaskIntoConstraints = false
    touchpad.stateProvider = { [weak self] in self?.controlState ?? PocketNativeControlState() }
    touchpad.onTouch = { [weak self] event in self?.onTouch?(event) }
    touchpad.onAction = { [weak self] action in self?.emitAction(action) }
    rootView.addSubview(touchpad)
    surface = touchpad

    actionBar.translatesAutoresizingMaskIntoConstraints = false
    actionBar.axis = .horizontal
    actionBar.distribution = .fillEqually
    actionBar.spacing = 10
    rootView.addSubview(actionBar)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor, constant: 9),
      header.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      header.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      header.heightAnchor.constraint(equalToConstant: 28),

      backButton.leadingAnchor.constraint(equalTo: header.leadingAnchor),
      backButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      backButton.widthAnchor.constraint(equalToConstant: 44),
      backButton.heightAnchor.constraint(equalToConstant: 44),

      titleLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

      helpButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
      helpButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      helpButton.widthAnchor.constraint(equalToConstant: 32),
      helpButton.heightAnchor.constraint(equalToConstant: 32),

      statusLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
      statusLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      statusLabel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      statusLabel.heightAnchor.constraint(equalToConstant: 33),

      touchpad.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 12),
      touchpad.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      touchpad.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),

      actionBar.topAnchor.constraint(equalTo: touchpad.bottomAnchor, constant: 12),
      actionBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
      actionBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -20),
      actionBar.bottomAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      actionBar.heightAnchor.constraint(equalToConstant: 40),
    ])

    view = rootView
    updateControlState(controlState)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    backgroundGradient.frame = view.bounds
    statusGradient.frame = statusLabel.bounds
  }

  func updateControlState(_ newState: PocketNativeControlState) {
    controlState = newState
    guard isViewLoaded else { return }
    titleLabel.text = newState.specString("title", fallback: "Glasses Remote")
    let connectedText = newState.specString("statusConnected", fallback: "Glasses Connected · Ready")
    let pausedText = newState.specString("statusPaused", fallback: "Paused · Tap to Resume")
    let disconnectedText = newState.specString("statusDisconnected", fallback: "Glasses Disconnected")
    statusLabel.text = newState.statusMessage
      ?? (newState.paused ? pausedText : (newState.connected ? connectedText : disconnectedText))
    statusLabel.textColor = (newState.statusMessage != nil || newState.paused)
      ? UIColor(red: 1, green: 161 / 255, blue: 181 / 255, alpha: 1)
      : UIColor(red: 99 / 255, green: 235 / 255, blue: 182 / 255, alpha: 1)
    rebuildActions(newState.specActions(), accentHex: newState.phoneSpec?["accentHex"] as? String)
    surface?.setNeedsDisplay()
  }

  private func rebuildActions(_ actions: [(id: String, label: String)], accentHex: String?) {
    actionBar.arrangedSubviews.forEach {
      actionBar.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }
    actionIds = actions.map(\.id)
    let border = pocketColorFromHex(accentHex) ?? UIColor(red: 107 / 255, green: 118 / 255, blue: 241 / 255, alpha: 0.65)
    for (index, item) in actions.enumerated() {
      let button = UIButton(type: .system)
      button.tag = index
      button.setTitle(item.label, for: .normal)
      button.setTitleColor(.white, for: .normal)
      button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
      button.backgroundColor = UIColor(white: 1, alpha: 0.08)
      button.layer.cornerRadius = 10
      button.layer.borderWidth = 1
      button.layer.borderColor = border.cgColor
      button.addTarget(self, action: #selector(actionButtonTapped(_:)), for: .touchUpInside)
      actionBar.addArrangedSubview(button)
    }
  }

  private func emitAction(_ action: String) {
    actionSequence += 1
    onAction?(action, actionSequence)
  }

  @objc private func backTapped() { emitAction("back") }
  @objc private func helpTapped() { emitAction("help") }

  @objc private func actionButtonTapped(_ sender: UIButton) {
    guard sender.tag >= 0, sender.tag < actionIds.count else { return }
    let action = actionIds[sender.tag]
    if action == "end" || action == "stop" {
      emitAction(action)
      onStop?()
      return
    }
    emitAction(action)
  }
}

private final class PocketDynamicTouchpadSurfaceView: UIView {
  var onTouch: (([String: Any]) -> Void)?
  var onAction: ((String) -> Void)?
  var stateProvider: (() -> PocketNativeControlState) = { PocketNativeControlState() }

  private var activeTouch: UITouch?
  private var lastPoint = CGPoint.zero
  private var beganAt = Date()
  private var didMove = false
  private var multiTouchBlocked = false
  private var sequence: Int64 = 0
  private var activeSequence: Int64 = 0
  private var activeGeneration: Int64 = 0
  private var wasPausedAtStart = false
  private var didEmitDown = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isMultipleTouchEnabled = true
    isOpaque = false
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    let strokeBounds = bounds.insetBy(dx: 0.5, dy: 0.5)
    let path = UIBezierPath(roundedRect: strokeBounds, cornerRadius: 12)
    path.lineWidth = 1

    context.saveGState()
    path.addClip()
    let colors = [
      UIColor(red: 41 / 255, green: 8 / 255, blue: 102 / 255, alpha: 1).cgColor,
      UIColor(red: 25 / 255, green: 18 / 255, blue: 63 / 255, alpha: 1).cgColor,
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
      context.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: bounds.width, y: bounds.height),
        options: []
      )
    }
    context.restoreGState()

    let controlState = stateProvider()
    let accent = pocketColorFromHex(controlState.phoneSpec?["accentHex"] as? String)
      ?? UIColor(red: 107 / 255, green: 118 / 255, blue: 241 / 255, alpha: 0.55)
    accent.setStroke()
    path.stroke()

    let title = controlState.statusMessage != nil
      ? controlState.specString("alertTitle", fallback: "Confirm Action")
      : controlState.paused
        ? controlState.specString("pausedTitle", fallback: "Tap to Resume")
        : controlState.specString("touchpadTitle", fallback: "Touch Anywhere")
    let subtitle = controlState.statusMessage
      ?? (controlState.paused
        ? controlState.specString("pausedSubtitle", fallback: "Interaction paused")
        : controlState.specString("touchpadSubtitle", fallback: "Move cursor on glasses"))
    let hint = controlState.specString("touchpadHint", fallback: "Lift to pause · Slide to move")

    drawCenteredText(title, y: 42, size: 20, color: .white, weight: .bold)
    drawCenteredText(
      subtitle,
      y: 74,
      size: 15,
      color: controlState.statusMessage != nil
        ? UIColor(red: 1, green: 161 / 255, blue: 181 / 255, alpha: 1)
        : UIColor(white: 1, alpha: 0.65)
    )
    drawCenteredText(
      hint,
      y: max(108, bounds.height - 28),
      size: 12,
      color: UIColor(red: 197 / 255, green: 174 / 255, blue: 223 / 255, alpha: 1)
    )
  }

  private func drawCenteredText(
    _ text: String,
    y: CGFloat,
    size: CGFloat,
    color: UIColor,
    weight: UIFont.Weight = .regular
  ) {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: size, weight: weight),
      .foregroundColor: color,
    ]
    let textSize = text.size(withAttributes: attributes)
    text.draw(at: CGPoint(x: bounds.midX - textSize.width / 2, y: y - textSize.height / 2), withAttributes: attributes)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = touches.first else { return }
    if activeTouch != nil || touches.count > 1 {
      multiTouchBlocked = true
      cancelActive()
      return
    }
    activeTouch = touch
    lastPoint = touch.location(in: self)
    beganAt = Date()
    didMove = false
    sequence += 1
    activeSequence = sequence
    activeGeneration = stateProvider().bridgeGeneration
    wasPausedAtStart = stateProvider().paused
    didEmitDown = !wasPausedAtStart
    if didEmitDown {
      emitTouch(action: "down")
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard !multiTouchBlocked, let activeTouch, touches.contains(activeTouch) else { return }
    let point = activeTouch.location(in: self)
    let dx = point.x - lastPoint.x
    let dy = point.y - lastPoint.y
    lastPoint = point
    if abs(dx) > 1 || abs(dy) > 1 { didMove = true }
    guard didEmitDown, !stateProvider().paused, dx != 0 || dy != 0 else { return }
    emitTouch(action: "move", deltaX: dx, deltaY: dy)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let activeTouch, touches.contains(activeTouch) else {
      if activeTouch == nil { multiTouchBlocked = false }
      return
    }
    finishTouch(cancelled: false)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let activeTouch, touches.contains(activeTouch) else {
      if activeTouch == nil { multiTouchBlocked = false }
      return
    }
    finishTouch(cancelled: true)
  }

  private func finishTouch(cancelled: Bool) {
    let paused = stateProvider().paused
    if didEmitDown {
      emitTouch(action: cancelled || paused ? "cancel" : "up")
    } else if wasPausedAtStart && !cancelled && !didMove && Date().timeIntervalSince(beganAt) <= 0.3 {
      onAction?("resume")
    }
    activeTouch = nil
    didMove = false
    multiTouchBlocked = false
    wasPausedAtStart = false
    didEmitDown = false
  }

  private func cancelActive() {
    if activeTouch != nil && didEmitDown { emitTouch(action: "cancel") }
    activeTouch = nil
    didMove = false
    wasPausedAtStart = false
    didEmitDown = false
  }

  private func emitTouch(action: String, deltaX: CGFloat = 0, deltaY: CGFloat = 0) {
    var event: [String: Any] = [
      "action": action,
      "pointerId": 1,
      "sequenceId": activeSequence,
      "bridgeGeneration": activeGeneration,
      "eventTimeMs": Int64(ProcessInfo.processInfo.systemUptime * 1000),
    ]
    if action == "move" {
      event["deltaX"] = Double(deltaX)
      event["deltaY"] = Double(deltaY)
    }
    onTouch?(event)
  }
}
