import Darwin
import Foundation

public typealias PocketDirectEventCallback = @convention(c) (
  UnsafePointer<UInt8>?,
  UnsafePointer<UInt8>?
) -> Void

internal final class PocketNativeBridgeDirectRuntime {
  static let shared = PocketNativeBridgeDirectRuntime()

  private static let retainedCAbiSymbols: [Any] = [
    pocket_native_bridge_direct_version,
    pocket_native_bridge_direct_alloc,
    pocket_native_bridge_direct_free,
    pocket_native_bridge_direct_invoke,
    pocket_native_bridge_direct_set_event_callback,
  ]

  private let lock = NSLock()
  private weak var plugin: PocketNativeBridgePlugin?
  private var callback: PocketDirectEventCallback?
  private var nextCallId: Int = 0

  private init() {}

  func attach(plugin: PocketNativeBridgePlugin) {
    _ = Self.retainedCAbiSymbols.count
    lock.lock()
    self.plugin = plugin
    lock.unlock()
  }

  func detach(plugin: PocketNativeBridgePlugin) {
    lock.lock()
    if self.plugin === plugin {
      self.plugin = nil
    }
    lock.unlock()
  }

  func setEventCallback(_ callback: PocketDirectEventCallback?) {
    lock.lock()
    self.callback = callback
    let activePlugin = plugin
    lock.unlock()
    if callback != nil {
      activePlugin?.replayDirectInitialState()
    }
  }

  func nextAsyncCallId() -> String {
    lock.lock()
    nextCallId += 1
    let id = "ios-direct-\(nextCallId)"
    lock.unlock()
    return id
  }

  func emit(domain: String, payload: [String: Any]) {
    let sanitized = Self.sanitizeJsonObject(payload)
    guard JSONSerialization.isValidJSONObject(sanitized),
          let data = try? JSONSerialization.data(withJSONObject: sanitized, options: []),
          let json = String(data: data, encoding: .utf8)
    else {
      return
    }
    guard let domainPtr = Self.duplicateUtf8(domain) else {
      return
    }
    guard let jsonPtr = Self.duplicateUtf8(json) else {
      free(domainPtr)
      return
    }

    lock.lock()
    if let cb = callback {
      cb(domainPtr, jsonPtr)
    } else {
      free(domainPtr)
      free(jsonPtr)
    }
    lock.unlock()
  }

  func invoke(domain: String, method: String, payloadJson: String) -> String {
    lock.lock()
    let activePlugin = plugin
    lock.unlock()

    guard let activePlugin else {
      return Self.encodeEnvelope([
        "ok": false,
        "error": [
          "code": "plugin_unavailable",
          "message": "PocketNativeBridgePlugin is not attached",
        ],
      ])
    }

    let args = Self.decodeArgs(payloadJson)
    switch domain {
    case "system":
      if method == "deviceInfo" {
        return Self.encodeEnvelope([
          "ok": true,
          "result": Self.runOnMainSync { activePlugin.deviceInfoPayload() },
        ])
      }
      if method == "openUrl" || method == "share" || method == "alert" {
        let callId = nextAsyncCallId()
        activePlugin.invokeSystemAsync(method: method, args: args) { result in
          self.emit(domain: "response", payload: [
            "callId": callId,
            "ok": true,
            "result": result,
          ])
        }
        return Self.encodeEnvelope([
          "ok": true,
          "pending": true,
          "callId": callId,
        ])
      }
      return Self.encodeEnvelope([
        "ok": false,
        "error": [
          "code": "unsupported_method",
          "message": "Unknown system method \(method)",
        ],
      ])

    case "display":
      let response = Self.runOnMainSync {
        activePlugin.invokeDisplayDirect(method: method, args: args)
      }
      return Self.encodeEnvelope(response)

    case "router":
      let response = Self.runOnMainSync {
        activePlugin.invokeRouterDirect(method: method, args: args)
      }
      return Self.encodeEnvelope(response)

    default:
      return Self.encodeEnvelope([
        "ok": false,
        "error": [
          "code": "unsupported_domain",
          "message": "Unknown direct bridge domain \(domain)",
        ],
      ])
    }
  }

  private static func runOnMainSync<T>(_ work: () -> T) -> T {
    if Thread.isMainThread {
      return work()
    }
    return DispatchQueue.main.sync(execute: work)
  }

  private static func decodeArgs(_ raw: String) -> [String: Any] {
    guard let data = raw.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
          let dict = parsed as? [String: Any]
    else {
      return [:]
    }
    return dict
  }

  private static func encodeEnvelope(_ payload: [String: Any]) -> String {
    let sanitized = sanitizeJsonObject(payload)
    guard JSONSerialization.isValidJSONObject(sanitized),
          let data = try? JSONSerialization.data(withJSONObject: sanitized, options: []),
          let json = String(data: data, encoding: .utf8)
    else {
      return "{\"ok\":false,\"error\":{\"code\":\"serialization_error\",\"message\":\"Failed to encode native response\"}}"
    }
    return json
  }

  private static func sanitizeJsonValue(_ value: Any) -> Any {
    if value is NSNull { return value }
    if let dict = value as? [String: Any] { return sanitizeJsonObject(dict) }
    if let array = value as? [Any] { return array.map(sanitizeJsonValue) }
    if let num = value as? NSNumber { return num }
    if value is String || value is Bool || value is Int || value is Double { return value }
    return String(describing: value)
  }

  private static func sanitizeJsonObject(_ dict: [String: Any]) -> [String: Any] {
    var out: [String: Any] = [:]
    for (k, v) in dict {
      out[k] = sanitizeJsonValue(v)
    }
    return out
  }

  static func duplicateUtf8(_ value: String) -> UnsafeMutablePointer<UInt8>? {
    guard let ptr = strdup(value) else { return nil }
    return UnsafeMutablePointer<UInt8>(OpaquePointer(ptr))
  }
}

@_cdecl("pocket_native_bridge_direct_version")
public func pocket_native_bridge_direct_version() -> Int32 {
  1
}

@_cdecl("pocket_native_bridge_direct_alloc")
public func pocket_native_bridge_direct_alloc(_ size: Int32) -> UnsafeMutablePointer<UInt8>? {
  let byteCount = max(1, Int(size))
  guard let raw = malloc(byteCount) else { return nil }
  return raw.assumingMemoryBound(to: UInt8.self)
}

@_cdecl("pocket_native_bridge_direct_free")
public func pocket_native_bridge_direct_free(_ ptr: UnsafeMutablePointer<UInt8>?) {
  guard let ptr else { return }
  free(ptr)
}

@_cdecl("pocket_native_bridge_direct_invoke")
public func pocket_native_bridge_direct_invoke(
  _ domainPtr: UnsafePointer<UInt8>?,
  _ methodPtr: UnsafePointer<UInt8>?,
  _ payloadPtr: UnsafePointer<UInt8>?
) -> UnsafeMutablePointer<UInt8>? {
  let domain = domainPtr.map { String(cString: $0) } ?? ""
  let method = methodPtr.map { String(cString: $0) } ?? ""
  let payload = payloadPtr.map { String(cString: $0) } ?? "{}"
  let json = PocketNativeBridgeDirectRuntime.shared.invoke(
    domain: domain,
    method: method,
    payloadJson: payload
  )
  return PocketNativeBridgeDirectRuntime.duplicateUtf8(json)
}

@_cdecl("pocket_native_bridge_direct_set_event_callback")
public func pocket_native_bridge_direct_set_event_callback(
  _ callback: PocketDirectEventCallback?
) {
  PocketNativeBridgeDirectRuntime.shared.setEventCallback(callback)
}
