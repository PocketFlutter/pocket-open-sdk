import Flutter
import Foundation
import UIKit

internal final class PocketExternalDisplaySession {
  private enum DisplayState: String {
    case available, unavailable, presenting, phone, unsupported
  }

  private enum PreviewError: LocalizedError {
    case flutterViewControllerUnavailable
    var errorDescription: String? { "The host FlutterViewController is unavailable" }
  }

  private var eventSink: FlutterEventSink?
  private var observerTokens: [NSObjectProtocol] = []
  private weak var externalScene: UIWindowScene?
  private var selectedExternalSceneId: String?
  private weak var phoneWindow: UIWindow?
  private var externalWindow: UIWindow?
  private var flutterViewController: FlutterViewController?
  private var originalPhoneRootViewController: UIViewController?
  private var originalExternalRootViewController: UIViewController?
  private var touchpadViewController: PocketDynamicTouchpadController?
  private weak var controllerPreviewViewController: PocketDynamicTouchpadController?
  private var controlState = PocketNativeControlState()
  private var accessoryRegistration: AnyObject?
  private var accessoryHost: UIViewController?
  private var accessoryWindow: UIWindow?
  private var isPresenting = false
  private var stoppedToPhone = false
  private var presentationRequestId: String?
  private var unsupportedPresentation = false

  init() {
    observeSceneLifecycle()
    syncConnectedScenes()
  }

  deinit {
    if Thread.isMainThread { teardown() }
    observerTokens.forEach(NotificationCenter.default.removeObserver)
  }

  func performOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
  }

  func setEventSink(_ eventSink: FlutterEventSink?) {
    performOnMain { [weak self] in
      guard let self else { return }
      self.eventSink = eventSink
      if eventSink != nil { self.emitDisplayState() }
    }
  }

  func status() -> [String: Any] {
    assert(Thread.isMainThread)
    ensureAccessoryRegistration()
    syncConnectedScenes()
    let targets = externalDisplayTargets()
    var snapshot: [String: Any] = [
      "state": displayState.rawValue,
      "available": !targets.isEmpty,
      "presenting": isPresenting,
      "simulated": false,
      "targets": targets,
      "selectedTargetId": selectedExternalSceneId ?? NSNull(),
    ]
    if let presentationRequestId { snapshot["requestId"] = presentationRequestId }
    return snapshot
  }

  func start(requestId: String? = nil) -> [String: Any] {
    assert(Thread.isMainThread)
    ensureAccessoryRegistration()
    syncConnectedScenes()
    let scenes = externalDisplayScenes()
    let resolvedTargetId = resolveExternalDisplayStartTargetId(
      selectedTargetId: selectedExternalSceneId,
      activeTargetId: externalScene.map { self.targetId(for: $0) },
      targetIds: scenes.map { self.targetId(for: $0) }
    )
    guard let resolvedTargetId,
          let scene = scenes.first(where: { self.targetId(for: $0) == resolvedTargetId })
    else {
      stoppedToPhone = false
      emitDisplayState(.unavailable)
      return status()
    }
    selectedExternalSceneId = resolvedTargetId
    externalScene = scene
    if isPresenting { return status() }
    presentationRequestId = requestId

    guard let phoneWindow = locatePhoneWindow(),
          let flutterVC = phoneWindow.rootViewController as? FlutterViewController
    else {
      unsupportedPresentation = true
      emitDisplayState(.unsupported)
      return status()
    }
    let extWindow = prepareExternalWindow(for: scene)
    let origPhone = phoneWindow.rootViewController
    let origExt = extWindow.rootViewController

    let touchpad = PocketDynamicTouchpadController(controlState: controlState)
    touchpad.onStop = { [weak self] in _ = self?.stop() }
    touchpad.onTouch = { [weak self] event in self?.emitTouch(event) }
    touchpad.onAction = { [weak self] action, seq in self?.emitControlAction(action, sequence: seq) }

    phoneWindow.rootViewController = touchpad
    phoneWindow.makeKeyAndVisible()
    extWindow.rootViewController = flutterVC
    extWindow.isHidden = false

    self.phoneWindow = phoneWindow
    self.externalWindow = extWindow
    self.flutterViewController = flutterVC
    self.originalPhoneRootViewController = origPhone
    self.originalExternalRootViewController = origExt
    self.touchpadViewController = touchpad
    self.isPresenting = true
    self.stoppedToPhone = false
    self.unsupportedPresentation = false
    emitDisplayState(.presenting)
    return status()
  }

  func stop(requestId: String? = nil) -> [String: Any] {
    assert(Thread.isMainThread)
    syncConnectedScenes()
    if let requestId, requestId != presentationRequestId { return status() }
    guard isPresenting else {
      presentationRequestId = nil
      unsupportedPresentation = false
      if externalScene != nil {
        stoppedToPhone = true
        emitDisplayState(.phone)
      }
      return status()
    }
    restorePhonePresentation()
    isPresenting = false
    presentationRequestId = nil
    unsupportedPresentation = false
    stoppedToPhone = externalScene != nil
    emitDisplayState(externalScene == nil ? .unavailable : .phone)
    return status()
  }

  func updateControlState(_ value: Any?) {
    assert(Thread.isMainThread)
    controlState = PocketNativeControlState.from(value, previous: controlState)
    touchpadViewController?.updateControlState(controlState)
    controllerPreviewViewController?.updateControlState(controlState)
  }

  func showControllerPreview() throws {
    assert(Thread.isMainThread)
    guard controllerPreviewViewController == nil else { return }
    guard let flutterVC = locatePhoneWindow()?.rootViewController as? FlutterViewController else {
      throw PreviewError.flutterViewControllerUnavailable
    }
    let preview = PocketDynamicTouchpadController(controlState: controlState)
    preview.modalPresentationStyle = .fullScreen
    preview.onStop = { [weak self] in self?.hideControllerPreview() }
    preview.onTouch = { [weak self] event in self?.emitTouch(event) }
    preview.onAction = { [weak self] action, seq in self?.emitControlAction(action, sequence: seq) }
    flutterVC.present(preview, animated: false)
    controllerPreviewViewController = preview
  }

  func hideControllerPreview() {
    assert(Thread.isMainThread)
    guard let preview = controllerPreviewViewController else { return }
    let payload: [String: Any] = [
      "type": "preview",
      "action": "closed",
      "bridgeGeneration": controlState.bridgeGeneration,
      "eventTimeMs": Int64(ProcessInfo.processInfo.systemUptime * 1000),
    ]
    eventSink?(payload)
    PocketNativeBridgeDirectRuntime.shared.emit(domain: "display", payload: payload)
    controllerPreviewViewController = nil
    preview.dismiss(animated: false)
  }

  func teardown() {
    assert(Thread.isMainThread)
    hideControllerPreview()
    if isPresenting {
      restorePhonePresentation()
      isPresenting = false
    }
    presentationRequestId = nil
    unregisterAccessory()
    eventSink = nil
  }

  @discardableResult
  func selectTarget(_ targetId: String?) -> Bool {
    assert(Thread.isMainThread)
    guard let targetId,
          let scene = externalDisplayScenes().first(where: { self.targetId(for: $0) == targetId }),
          canSelectExternalDisplayTarget(
            isPresenting: isPresenting,
            currentTargetId: externalScene.map { self.targetId(for: $0) },
            requestedTargetId: targetId
          )
    else { return false }
    selectedExternalSceneId = targetId
    externalScene = scene
    if !isPresenting { presentationRequestId = nil }
    unsupportedPresentation = false
    stoppedToPhone = false
    emitDisplayState()
    return true
  }

  private var displayState: DisplayState {
    if isPresenting { return .presenting }
    if externalDisplayScenes().isEmpty { return .unavailable }
    if unsupportedPresentation { return .unsupported }
    if externalScene == nil { return .available }
    return stoppedToPhone ? .phone : .available
  }

  private func observeSceneLifecycle() {
    let center = NotificationCenter.default
    observerTokens.append(center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { [weak self] n in
      if let scene = n.object as? UIScene, self?.isExternalDisplayScene(scene) == true {
        self?.syncConnectedScenes()
      }
    })
    observerTokens.append(center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] _ in
      self?.hideControllerPreview()
      self?.syncConnectedScenes()
    })
  }

  private func syncConnectedScenes() {
    assert(Thread.isMainThread)
    let scenes = externalDisplayScenes()
    let currentTargetId = externalScene.map { self.targetId(for: $0) }
    let prevSelected = selectedExternalSceneId
    let selection = reconcileExternalDisplaySelection(
      selectedTargetId: selectedExternalSceneId,
      activeTargetId: currentTargetId,
      targetIds: scenes.map { self.targetId(for: $0) }
    )
    selectedExternalSceneId = selection.selectedTargetId
    guard let activeId = selection.activeTargetId,
          let scene = scenes.first(where: { self.targetId(for: $0) == activeId })
    else {
      hideControllerPreview()
      if isPresenting {
        restorePhonePresentation()
        isPresenting = false
        touchpadViewController = nil
      }
      externalScene = nil
      externalWindow = nil
      originalExternalRootViewController = nil
      stoppedToPhone = false
      unsupportedPresentation = false
      selectedExternalSceneId = nil
      presentationRequestId = nil
      emitDisplayState(.unavailable)
      return
    }
    if currentTargetId != activeId {
      hideControllerPreview()
      if isPresenting {
        restorePhonePresentation()
        isPresenting = false
        touchpadViewController = nil
        stoppedToPhone = true
      }
      externalWindow = nil
      originalExternalRootViewController = nil
      presentationRequestId = nil
      unsupportedPresentation = false
    }
    externalScene = scene
    if currentTargetId != activeId || prevSelected != selectedExternalSceneId {
      emitDisplayState()
    }
  }

  private func externalDisplayScenes() -> [UIWindowScene] {
    UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter(isExternalDisplayScene)
      .sorted { $0.session.persistentIdentifier < $1.session.persistentIdentifier }
  }

  private func targetId(for scene: UIWindowScene) -> String {
    "ios-scene-\(scene.session.persistentIdentifier)"
  }

  private func externalDisplayTargets() -> [[String: String]] {
    externalDisplayScenes().enumerated().map { index, scene in
      let configured = scene.session.configuration.name?.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = configured?.isEmpty == false ? configured! : "External Display \(index + 1)"
      return ["id": targetId(for: scene), "name": name, "kind": "display"]
    }
  }

  private func isExternalDisplayScene(_ scene: UIScene) -> Bool {
    if scene.session.role == .windowExternalDisplay { return true }
    if #available(iOS 16.0, *), scene.session.role == .windowExternalDisplayNonInteractive { return true }
    return false
  }

  private func locatePhoneWindow() -> UIWindow? {
    if let phoneWindow, !phoneWindow.isHidden, phoneWindow.rootViewController != nil { return phoneWindow }
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { !isExternalDisplayScene($0) }
      .flatMap(\.windows)
      .filter { !$0.isHidden && $0.alpha > 0 && $0.rootViewController != nil }
    return windows.first(where: { $0.rootViewController is FlutterViewController })
      ?? windows.first(where: \.isKeyWindow)
  }

  private func prepareExternalWindow(for scene: UIWindowScene) -> UIWindow {
    if let externalWindow,
       externalWindow.windowScene?.session.persistentIdentifier == scene.session.persistentIdentifier {
      return externalWindow
    }
    let window = scene.windows.first ?? UIWindow(windowScene: scene)
    if window.rootViewController == nil {
      let placeholder = UIViewController()
      placeholder.view.backgroundColor = .black
      window.rootViewController = placeholder
    }
    return window
  }

  private func restorePhonePresentation() {
    if let externalWindow {
      let placeholder = UIViewController()
      placeholder.view.backgroundColor = .black
      externalWindow.rootViewController = originalExternalRootViewController ?? placeholder
      externalWindow.isHidden = false
    }
    if let phoneWindow {
      phoneWindow.rootViewController = originalPhoneRootViewController ?? flutterViewController
      phoneWindow.makeKeyAndVisible()
    }
    touchpadViewController = nil
    flutterViewController = nil
    originalPhoneRootViewController = nil
    originalExternalRootViewController = nil
  }

  private func ensureAccessoryRegistration() {
    #if POCKET_HAS_IOS27_SDK
    guard #available(iOS 27.0, *) else { return }
    guard accessoryRegistration == nil,
          let phoneWindow = locatePhoneWindow(),
          phoneWindow.rootViewController is FlutterViewController,
          let phoneScene = phoneWindow.windowScene
    else { return }
    let host = UIViewController()
    host.view.backgroundColor = .clear
    host.view.isUserInteractionEnabled = false
    let regWindow = UIWindow(windowScene: phoneScene)
    regWindow.frame = phoneWindow.bounds
    regWindow.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue - 1)
    regWindow.isOpaque = false
    regWindow.backgroundColor = .clear
    regWindow.isUserInteractionEnabled = false
    regWindow.rootViewController = host
    regWindow.isHidden = false
    accessoryHost = host
    accessoryWindow = regWindow
    self.phoneWindow = phoneWindow

    let config = UISceneConfiguration()
    config.sceneClass = UIWindowScene.self
    config.delegateClass = PocketExternalDisplaySceneDelegate.self
    let accessory = UISceneAccessory.externalNonInteractive(sceneConfiguration: config)
    let registration = host.registerSceneAccessory(accessory)
    registration.isEnabled = true
    accessoryRegistration = registration
    DispatchQueue.main.async { [weak self] in
      self?.syncConnectedScenes()
      self?.emitDisplayState()
    }
    #endif
  }

  private func unregisterAccessory() {
    #if POCKET_HAS_IOS27_SDK
    if #available(iOS 27.0, *),
       let registration = accessoryRegistration as? UISceneAccessoryRegistration,
       let host = accessoryHost {
      registration.isEnabled = false
      host.unregisterSceneAccessory(registration)
    }
    #endif
    accessoryRegistration = nil
    accessoryWindow?.isHidden = true
    accessoryWindow?.rootViewController = nil
    accessoryWindow = nil
    accessoryHost = nil
  }

  internal func emitCurrentDisplayState() {
    emitDisplayState()
  }

  private func emitDisplayState(_ state: DisplayState? = nil) {
    let resolved = state ?? displayState
    let targets = externalDisplayTargets()
    var event: [String: Any] = [
      "type": "display",
      "state": resolved.rawValue,
      "available": !targets.isEmpty,
      "presenting": isPresenting,
      "simulated": false,
      "targets": targets,
      "selectedTargetId": selectedExternalSceneId ?? NSNull(),
    ]
    if let presentationRequestId { event["requestId"] = presentationRequestId }
    eventSink?(event)
    PocketNativeBridgeDirectRuntime.shared.emit(domain: "display", payload: event)
  }

  private func emitTouch(_ event: [String: Any]) {
    var payload = event
    payload["type"] = "touch"
    eventSink?(payload)
    PocketNativeBridgeDirectRuntime.shared.emit(domain: "display", payload: payload)
  }

  private func emitControlAction(_ action: String, sequence: Int64) {
    let payload: [String: Any] = [
      "type": "control",
      "action": action,
      "sequenceId": sequence,
      "bridgeGeneration": controlState.bridgeGeneration,
      "eventTimeMs": Int64(ProcessInfo.processInfo.systemUptime * 1000),
    ]
    eventSink?(payload)
    PocketNativeBridgeDirectRuntime.shared.emit(domain: "display", payload: payload)
  }
}
