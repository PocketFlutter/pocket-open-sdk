import Flutter
import Foundation
import UIKit

private let systemChannelName = "dev.pocketjs.native_bridge/system"
private let displayMethodChannelName = "dev.pocketjs.native_bridge/external_display_methods"
private let displayEventChannelName = "dev.pocketjs.native_bridge/external_display_events"
private let airPlayPickerViewType = "dev.pocketjs.native_bridge/airplay_picker"

public final class PocketNativeBridgePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private let session = PocketExternalDisplaySession()
  private let hybridRouterBridge = PocketHybridRouterBridge()
  private var systemChannel: FlutterMethodChannel?
  private var displayMethodChannel: FlutterMethodChannel?
  private var displayEventChannel: FlutterEventChannel?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = PocketNativeBridgePlugin()

    let sysChannel = FlutterMethodChannel(
      name: systemChannelName,
      binaryMessenger: registrar.messenger()
    )
    sysChannel.setMethodCallHandler(instance.handleSystemCall)
    instance.systemChannel = sysChannel

    let methodChannel = FlutterMethodChannel(
      name: displayMethodChannelName,
      binaryMessenger: registrar.messenger()
    )
    registrar.addMethodCallDelegate(instance, channel: methodChannel)
    instance.displayMethodChannel = methodChannel

    let eventChannel = FlutterEventChannel(
      name: displayEventChannelName,
      binaryMessenger: registrar.messenger()
    )
    eventChannel.setStreamHandler(instance)
    instance.displayEventChannel = eventChannel

    instance.hybridRouterBridge.attach(messenger: registrar.messenger())

    registrar.register(PocketAirPlayPickerFactory(), withId: airPlayPickerViewType)
    PocketNativeBridgeDirectRuntime.shared.attach(plugin: instance)
    registrar.publish(instance)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    PocketNativeBridgeDirectRuntime.shared.detach(plugin: self)
    let session = self.session
    if Thread.isMainThread {
      session.teardown()
    } else {
      DispatchQueue.main.sync {
        session.teardown()
      }
    }
    hybridRouterBridge.detach()
    systemChannel?.setMethodCallHandler(nil)
    displayEventChannel?.setStreamHandler(nil)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "status":
      session.performOnMain { result(self.session.status()) }
    case "start":
      let requestId = (call.arguments as? [String: Any])?["requestId"] as? String
      session.performOnMain { result(self.session.start(requestId: requestId)) }
    case "selectTarget":
      session.performOnMain {
        _ = self.session.selectTarget(call.arguments as? String)
        result(self.session.status())
      }
    case "stop":
      let requestId = (call.arguments as? [String: Any])?["requestId"] as? String
      session.performOnMain { result(self.session.stop(requestId: requestId)) }
    case "setControlState":
      session.performOnMain {
        self.session.updateControlState(call.arguments)
        result(nil)
      }
    case "showControllerPreview":
      session.performOnMain {
        do {
          try self.session.showControllerPreview()
          result(nil)
        } catch {
          result(FlutterError(
            code: "controller_preview_show_failed",
            message: error.localizedDescription,
            details: nil
          ))
        }
      }
    case "hideControllerPreview":
      session.performOnMain {
        self.session.hideControllerPreview()
        result(nil)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  public func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    session.setEventSink(events)
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    session.setEventSink(nil)
    return nil
  }

  internal func replayDirectInitialState() {
    session.performOnMain {
      _ = self.session.status()
      self.session.emitCurrentDisplayState()
    }
  }

  internal func invokeDisplayDirect(method: String, args: [String: Any]) -> [String: Any] {
    switch method {
    case "status":
      return ["ok": true, "result": session.status()]
    case "start":
      let requestId = args["requestId"] as? String
      return ["ok": true, "result": session.start(requestId: requestId)]
    case "selectTarget":
      let targetId = args["targetId"] as? String
      _ = session.selectTarget(targetId)
      return ["ok": true, "result": session.status()]
    case "stop":
      let requestId = args["requestId"] as? String
      return ["ok": true, "result": session.stop(requestId: requestId)]
    case "setControlState":
      session.updateControlState(args)
      return ["ok": true, "result": ["updated": true]]
    case "showControllerPreview":
      do {
        try session.showControllerPreview()
        return ["ok": true, "result": ["visible": true]]
      } catch {
        return [
          "ok": false,
          "error": [
            "code": "controller_preview_show_failed",
            "message": error.localizedDescription,
          ],
        ]
      }
    case "hideControllerPreview":
      session.hideControllerPreview()
      return ["ok": true, "result": ["visible": false]]
    default:
      return [
        "ok": false,
        "error": [
          "code": "unsupported_method",
          "message": "Unknown display method \(method)",
        ],
      ]
    }
  }

  internal func invokeRouterDirect(method: String, args: [String: Any]) -> [String: Any] {
    hybridRouterBridge.invokeDirect(method: method, args: args)
  }

  internal func deviceInfoPayload() -> [String: Any] {
    let device = UIDevice.current
    let isSimulator = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil
    return [
      "available": true,
      "platform": "ios",
      "name": device.name,
      "model": device.model,
      "systemName": device.systemName,
      "systemVersion": device.systemVersion,
      "isPhysicalDevice": !isSimulator,
    ]
  }

  internal func invokeSystemAsync(
    method: String,
    args: [String: Any],
    reply: @escaping ([String: Any]) -> Void
  ) {
    switch method {
    case "deviceInfo":
      DispatchQueue.main.async {
        reply(self.deviceInfoPayload())
      }
    case "openUrl":
      guard let rawUrl = args["url"] as? String, let url = URL(string: rawUrl) else {
        reply(["opened": false, "available": true, "error": "invalid_url"])
        return
      }
      DispatchQueue.main.async {
        UIApplication.shared.open(url, options: [:]) { success in
          reply(["opened": success, "available": true, "url": rawUrl])
        }
      }
    case "share":
      var items: [Any] = []
      if let title = args["title"] as? String, !title.isEmpty { items.append(title) }
      if let text = args["text"] as? String, !text.isEmpty { items.append(text) }
      if let rawUrl = args["url"] as? String, let url = URL(string: rawUrl) { items.append(url) }
      guard !items.isEmpty else {
        reply(["shared": false, "available": true])
        return
      }
      DispatchQueue.main.async {
        guard let presenter = self.topPresenter() else {
          reply(["shared": false, "available": false])
          return
        }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, _ in
          reply(["shared": completed, "available": true])
        }
        if let popover = sheet.popoverPresentationController {
          popover.sourceView = presenter.view
          popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        }
        presenter.present(sheet, animated: true)
      }
    case "alert":
      let title = (args["title"] as? String) ?? "Alert"
      let message = args["message"] as? String
      let filteredActions = (args["actions"] as? [String])?.filter { !$0.isEmpty } ?? []
      let actions = filteredActions.isEmpty ? ["OK"] : filteredActions
      DispatchQueue.main.async {
        guard let presenter = self.topPresenter() else {
          reply(["dismissed": true, "available": false, "selectedIndex": -1])
          return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for (index, label) in actions.enumerated() {
          alert.addAction(UIAlertAction(title: label, style: .default) { _ in
            reply([
              "dismissed": false,
              "available": true,
              "selectedIndex": index,
              "selectedLabel": label,
            ])
          })
        }
        presenter.present(alert, animated: true)
      }
    default:
      reply(["available": false, "error": "unsupported_method"])
    }
  }

  private func handleSystemCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "deviceInfo", "openUrl", "share", "alert":
      invokeSystemAsync(method: call.method, args: args) { payload in
        result(payload)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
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
}
