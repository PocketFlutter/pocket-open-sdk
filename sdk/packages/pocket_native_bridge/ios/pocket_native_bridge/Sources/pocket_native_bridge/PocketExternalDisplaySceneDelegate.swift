import AVKit
import Flutter
import UIKit

/// Scene delegate used by external display window scenes. Holds a black
/// placeholder until `start()` moves the single host `FlutterViewController`.
@objc(PocketExternalDisplaySceneDelegate)
public final class PocketExternalDisplaySceneDelegate: NSObject, UIWindowSceneDelegate {
  public var window: UIWindow?

  public func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: windowScene)
    let placeholder = UIViewController()
    placeholder.view.backgroundColor = .black
    window.rootViewController = placeholder
    window.isHidden = false
    self.window = window
  }

  public func sceneDidDisconnect(_ scene: UIScene) {
    window = nil
  }
}

internal struct PocketExternalDisplaySelection: Equatable {
  let selectedTargetId: String?
  let activeTargetId: String?
}

internal func canSelectExternalDisplayTarget(
  isPresenting: Bool,
  currentTargetId: String?,
  requestedTargetId: String
) -> Bool {
  !isPresenting || currentTargetId == requestedTargetId
}

internal func reconcileExternalDisplaySelection(
  selectedTargetId: String?,
  activeTargetId: String?,
  targetIds: [String]
) -> PocketExternalDisplaySelection {
  let ids = Set(targetIds)
  let selected = selectedTargetId.flatMap { ids.contains($0) ? $0 : nil }
  let active = selected
    ?? activeTargetId.flatMap { ids.contains($0) ? $0 : nil }
    ?? targetIds.first
  return PocketExternalDisplaySelection(
    selectedTargetId: selected,
    activeTargetId: active
  )
}

internal func resolveExternalDisplayStartTargetId(
  selectedTargetId: String?,
  activeTargetId: String?,
  targetIds: [String]
) -> String? {
  let ids = Set(targetIds)
  return selectedTargetId.flatMap { ids.contains($0) ? $0 : nil }
    ?? activeTargetId.flatMap { ids.contains($0) ? $0 : nil }
    ?? targetIds.first
}

/// PlatformView factory rendering Apple's native `AVRoutePickerView` for AirPlay.
internal final class PocketAirPlayPickerFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    PocketAirPlayPickerPlatformView(frame: frame, arguments: args)
  }
}

private final class PocketAirPlayPickerPlatformView: NSObject, FlutterPlatformView {
  private let container: UIView

  init(frame: CGRect, arguments args: Any?) {
    let picker = AVRoutePickerView(frame: frame)
    picker.prioritizesVideoDevices = true
    picker.tintColor = .white
    picker.activeTintColor = UIColor(red: 99 / 255, green: 235 / 255, blue: 182 / 255, alpha: 1)
    if let map = args as? [String: Any],
       let accentHex = map["accentHex"] as? String,
       let color = pocketColorFromHex(accentHex) {
      picker.activeTintColor = color
    }
    container = picker
    super.init()
  }

  func view() -> UIView {
    container
  }
}
