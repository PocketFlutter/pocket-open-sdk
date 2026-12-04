import Flutter
import Foundation
import UIKit

private let hybridRouterMethodChannelName = "dev.pocketjs.native_bridge/hybrid_router_methods"
private let hybridRouterEventChannelName = "dev.pocketjs.native_bridge/hybrid_router_events"

public typealias PocketNativeRouteFactory = (
  _ uri: String,
  _ title: String?,
  _ params: [String: Any],
  _ completion: @escaping ([String: Any]) -> Void
) -> UIViewController

public typealias PocketContainerViewControllerFactory = (
  _ uri: String,
  _ title: String?,
  _ params: [String: Any]
) -> UIViewController

/// Shared iOS UIKit hybrid router coordinating `native://` view controllers,
/// `pocket://` container factories, and UINavigationController pop gestures.
public final class PocketHybridRouter {
  public static let shared = PocketHybridRouter()

  private var nativeRoutes: [String: PocketNativeRouteFactory] = [:]
  private var pocketContainerFactory: PocketContainerViewControllerFactory?
  private var presentedControllers: [String: UIViewController] = [:]
  private var presentedOrder: [String] = []
  private var completionHandlers: [String: ([String: Any]) -> Void] = [:]
  private var programmaticPops: Set<String> = []
  private var canPopInPocket: Bool = false
  private var localSequence: Int = 0
  internal weak var bridge: PocketHybridRouterBridge?

  private init() {}

  public func registerNativeRoute(
    _ routeKey: String,
    factory: @escaping PocketNativeRouteFactory
  ) {
    performOnMain {
      self.nativeRoutes[routeKey] = factory
    }
  }

  public func registerPocketContainerFactory(
    _ factory: @escaping PocketContainerViewControllerFactory
  ) {
    performOnMain {
      self.pocketContainerFactory = factory
    }
  }

  public func open(
    uri: String,
    title: String? = nil,
    params: [String: Any] = [:],
    onResult: (([String: Any]) -> Void)? = nil
  ) {
    performOnMain {
      self.localSequence += 1
      let entryId = "native-\(self.localSequence)"
      if let onResult {
        self.completionHandlers[entryId] = onResult
      }
      _ = self.presentRoute(
        entryId: entryId,
        uri: uri,
        title: title,
        params: params
      )
    }
  }

  public func setCanPop(_ canPop: Bool, routeId: String? = nil) {
    performOnMain {
      self.canPopInPocket = canPop
      self.activeNavigationController?.interactivePopGestureRecognizer?.isEnabled = !canPop
      _ = routeId
    }
  }

  internal func presentRoute(
    entryId: String,
    uri: String,
    title: String?,
    params: [String: Any]
  ) -> Bool {
    assert(Thread.isMainThread)
    let viewController: UIViewController
    if let factory = routeFactory(for: uri) {
      viewController = factory(uri, title, params) { [weak self] payload in
        self?.finishRoute(entryId: entryId, payload: payload, popController: true)
      }
    } else if uri.hasPrefix("pocket://"), let pocketFactory = pocketContainerFactory {
      viewController = pocketFactory(uri, title, params)
    } else if uri.hasPrefix("native://") {
      let controller = PocketDefaultNativeRouteViewController(
        entryId: entryId,
        uri: uri,
        routeTitle: title,
        params: params
      )
      controller.onPushPocket = { [weak self] nextUri, nextTitle, nextParams in
        guard let self else { return }
        if let pocketFactory = self.pocketContainerFactory {
          let vc = pocketFactory(nextUri, nextTitle, nextParams)
          if let nav = controller.navigationController {
            nav.pushViewController(vc, animated: true)
          } else {
            controller.present(vc, animated: true)
          }
        } else {
          self.bridge?.emit([
            "type": "pushRequest",
            "uri": nextUri,
            "title": nextTitle ?? NSNull(),
            "params": nextParams,
          ])
        }
      }
      controller.onFinish = { [weak self] payload in
        self?.finishRoute(entryId: entryId, payload: payload, popController: false)
      }
      viewController = controller
    } else {
      return false
    }

    presentedControllers[entryId] = viewController
    presentedOrder.removeAll { $0 == entryId }
    presentedOrder.append(entryId)
    if let nav = activeNavigationController {
      nav.interactivePopGestureRecognizer?.isEnabled = !canPopInPocket
      nav.pushViewController(viewController, animated: true)
      return true
    }
    guard let presenter = topPresenter() else {
      presentedControllers.removeValue(forKey: entryId)
      presentedOrder.removeAll { $0 == entryId }
      return false
    }
    let nav = UINavigationController(rootViewController: viewController)
    nav.modalPresentationStyle = .fullScreen
    nav.interactivePopGestureRecognizer?.isEnabled = !canPopInPocket
    presenter.present(nav, animated: true)
    return true
  }

  internal func dismissRoute(entryId: String?, clearCompletion: Bool = true) -> Bool {
    assert(Thread.isMainThread)
    guard let targetId = entryId ?? presentedOrder.last,
          let vc = presentedControllers.removeValue(forKey: targetId) else {
      return false
    }
    presentedOrder.removeAll { $0 == targetId }
    programmaticPops.insert(targetId)
    if clearCompletion {
      completionHandlers.removeValue(forKey: targetId)
    }
    if let nav = vc.navigationController {
      if nav.viewControllers.first === vc && nav.viewControllers.count == 1 && nav.presentingViewController != nil {
        nav.dismiss(animated: true)
      } else if nav.topViewController === vc {
        nav.popViewController(animated: true)
      } else {
        nav.setViewControllers(nav.viewControllers.filter { $0 !== vc }, animated: true)
      }
    } else if vc.presentingViewController != nil {
      vc.dismiss(animated: true)
    }
    return true
  }

  private func finishRoute(
    entryId: String,
    payload: [String: Any],
    popController: Bool
  ) {
    performOnMain {
      if self.programmaticPops.remove(entryId) != nil {
        return
      }
      let completion = self.completionHandlers.removeValue(forKey: entryId)
      if popController {
        _ = self.dismissRoute(entryId: entryId, clearCompletion: false)
      } else {
        self.presentedControllers.removeValue(forKey: entryId)
        self.presentedOrder.removeAll { $0 == entryId }
      }
      completion?(payload)
      var event = payload
      event["type"] = "popRequest"
      event["entryId"] = entryId
      self.bridge?.emit(event)
    }
  }

  private func routeFactory(for uri: String) -> PocketNativeRouteFactory? {
    if let exact = nativeRoutes[uri] { return exact }
    if let host = URL(string: uri)?.host, let byHost = nativeRoutes[host] {
      return byHost
    }
    return nil
  }

  public var activeNavigationController: UINavigationController? {
    var current = topPresenter()
    while let controller = current {
      if let nav = controller as? UINavigationController {
        return nav
      }
      if let nav = controller.navigationController {
        return nav
      }
      current = controller.presentingViewController
    }
    return nil
  }

  private func topPresenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow && !$0.isHidden })
      ?? scenes.flatMap(\.windows).first(where: { !$0.isHidden })
    var current = keyWindow?.rootViewController
    while let presented = current?.presentedViewController {
      current = presented
    }
    return current
  }

  internal func performOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
  }
}

/// Default UIKit view controller presented for `native://` hybrid routes when
/// no custom native route factory is registered.
public final class PocketDefaultNativeRouteViewController: UIViewController {
  private let entryId: String
  private let uri: String
  private let routeTitle: String?
  private let params: [String: Any]
  private var finished = false

  internal var onPushPocket: ((String, String?, [String: Any]) -> Void)?
  internal var onFinish: (([String: Any]) -> Void)?

  public init(
    entryId: String,
    uri: String,
    routeTitle: String?,
    params: [String: Any]
  ) {
    self.entryId = entryId
    self.uri = uri
    self.routeTitle = routeTitle
    self.params = params
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    title = routeTitle ?? uri
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .close,
      target: self,
      action: #selector(handleCloseTapped)
    )

    let badgeLabel = UILabel()
    badgeLabel.text = "NATIVE"
    badgeLabel.font = .preferredFont(forTextStyle: .caption1)
    badgeLabel.textColor = .secondaryLabel

    let uriLabel = UILabel()
    uriLabel.text = uri
    uriLabel.font = .preferredFont(forTextStyle: .headline)
    uriLabel.numberOfLines = 0

    let pushPocketButton = UIButton(type: .system)
    pushPocketButton.setTitle("Push Nested Pocket Page", for: .normal)
    pushPocketButton.addTarget(self, action: #selector(handlePushPocketTapped), for: .touchUpInside)

    let returnButton = UIButton(type: .system)
    returnButton.setTitle("Return Result & Pop", for: .normal)
    returnButton.addTarget(self, action: #selector(handleReturnTapped), for: .touchUpInside)

    let stack = UIStackView(arrangedSubviews: [
      badgeLabel,
      uriLabel,
      pushPocketButton,
      returnButton,
    ])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
    ])
  }

  public override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if !finished && (isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true) {
      finished = true
      onFinish?(["cancelled": true, "reason": "native_dismissed"])
    }
  }

  @objc private func handlePushPocketTapped() {
    let nestedUri = (params["nestedPocketUri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let nestedTitle = (params["nestedPocketTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let targetUri = (nestedUri?.isEmpty == false) ? nestedUri! : "pocket://home"
    let targetTitle = (nestedTitle?.isEmpty == false) ? nestedTitle! : "Nested Pocket Page"
    onPushPocket?(targetUri, targetTitle, ["nested": true, "from": entryId])
  }

  @objc private func handleReturnTapped() {
    completeAndDismiss(payload: [
      "cancelled": false,
      "value": ["returnedFrom": uri, "ok": true],
    ])
  }

  @objc private func handleCloseTapped() {
    completeAndDismiss(payload: ["cancelled": true, "reason": "native_close"])
  }

  private func completeAndDismiss(payload: [String: Any]) {
    guard !finished else { return }
    finished = true
    onFinish?(payload)
    if let nav = navigationController, nav.viewControllers.first !== self {
      nav.popViewController(animated: true)
    } else {
      dismiss(animated: true)
    }
  }
}

internal final class PocketHybridRouterBridge: NSObject, FlutterStreamHandler {
  private var methodChannel: FlutterMethodChannel?
  private var eventChannel: FlutterEventChannel?
  private var eventSink: FlutterEventSink?

  func attach(messenger: FlutterBinaryMessenger) {
    PocketHybridRouter.shared.bridge = self
    let methods = FlutterMethodChannel(
      name: hybridRouterMethodChannelName,
      binaryMessenger: messenger
    )
    methods.setMethodCallHandler(handle)
    methodChannel = methods

    let events = FlutterEventChannel(
      name: hybridRouterEventChannelName,
      binaryMessenger: messenger
    )
    events.setStreamHandler(self)
    eventChannel = events
  }

  func detach() {
    methodChannel?.setMethodCallHandler(nil)
    eventChannel?.setStreamHandler(nil)
    methodChannel = nil
    eventChannel = nil
    eventSink = nil
    if PocketHybridRouter.shared.bridge === self {
      PocketHybridRouter.shared.bridge = nil
    }
  }

  func emit(_ payload: [String: Any]) {
    PocketHybridRouter.shared.performOnMain { [weak self] in
      self?.eventSink?(payload)
    }
    PocketNativeBridgeDirectRuntime.shared.emit(domain: "router", payload: payload)
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  internal func invokeDirect(method: String, args: [String: Any]) -> [String: Any] {
    guard let payload = dispatchSync(method: method, args: args) else {
      return [
        "ok": false,
        "error": [
          "code": "unsupported_method",
          "message": "Unknown router method \(method)",
        ],
      ]
    }
    return ["ok": true, "result": payload]
  }

  private func dispatchSync(method: String, args: [String: Any]) -> [String: Any]? {
    assert(Thread.isMainThread)
    switch method {
    case "push":
      let entryId = (args["entryId"] as? String) ?? ""
      let uri = (args["uri"] as? String) ?? ""
      let title = args["title"] as? String
      let params = args["params"] as? [String: Any] ?? [:]
      let presented = PocketHybridRouter.shared.presentRoute(
        entryId: entryId,
        uri: uri,
        title: title,
        params: params
      )
      return [
        "accepted": true,
        "presented": presented,
        "entryId": entryId,
        "uri": uri,
      ]
    case "pop":
      let entryId = args["entryId"] as? String
      let popped = PocketHybridRouter.shared.dismissRoute(entryId: entryId)
      return ["popped": popped]
    case "replace":
      let entryId = (args["entryId"] as? String) ?? ""
      let uri = (args["uri"] as? String) ?? ""
      let title = args["title"] as? String
      let params = args["params"] as? [String: Any] ?? [:]
      _ = PocketHybridRouter.shared.dismissRoute(entryId: nil)
      let presented = PocketHybridRouter.shared.presentRoute(
        entryId: entryId,
        uri: uri,
        title: title,
        params: params
      )
      return [
        "accepted": true,
        "presented": presented,
        "entryId": entryId,
        "uri": uri,
      ]
    case "setCanPop":
      let canPop = (args["canPop"] as? Bool) ?? false
      let routeId = args["routeId"] as? String
      PocketHybridRouter.shared.setCanPop(canPop, routeId: routeId)
      return ["canPop": canPop, "nativeGestureEnabled": !canPop]
    default:
      return nil
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "push", "pop", "replace", "setCanPop":
      PocketHybridRouter.shared.performOnMain {
        if let payload = self.dispatchSync(method: call.method, args: args) {
          result(payload)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
