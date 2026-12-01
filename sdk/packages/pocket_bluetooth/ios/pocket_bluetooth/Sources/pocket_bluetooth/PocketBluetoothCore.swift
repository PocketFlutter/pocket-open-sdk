import CoreBluetooth
import Foundation

public typealias PocketBluetoothResult = ([String: Any]) -> Void
public typealias PocketBluetoothEventSink = ([String: Any]) -> Void

public final class PocketBluetoothCore: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  public static let shared = PocketBluetoothCore()
  internal var hardwareEventSink: PocketBluetoothEventSink?
  internal var bufferedHardwareEvents: [[String: Any]] = []
  internal let maxBufferedHardwareEvents = 128
  internal let bleQueue = DispatchQueue(label: "com.pocketnexus.host.hardware.bluetooth", qos: .userInitiated)
  internal let streamQueue = DispatchQueue(label: "com.pocketnexus.host.hardware.bluetooth.streams", qos: .userInitiated)
  internal var central: CBCentralManager?
  // CoreBluetooth reports the initial manager state asynchronously. Keep the
  // state explicit so a first request/scan never treats `.unknown` as
  // powered-on (or as a permission denial).
  internal var centralState: CBManagerState = .unknown
  internal var centralStateGeneration: UInt64 = 0
  internal struct CentralStateWaiter {
    let id: UInt64
    let timeout: DispatchWorkItem
    let completion: (CBManagerState) -> Void
  }
  internal var centralStateWaiters: [CentralStateWaiter] = []
  internal var nextCentralStateWaiterId: UInt64 = 0
  internal var discovered: [String: CBPeripheral] = [:]
  internal var discoveredInfo: [String: [String: Any]] = [:]
  internal var pendingScanResult: PocketBluetoothResult?
  internal var pendingScanSessionId: String?
  internal var pendingScanToken: String?
  internal var scanProgressStreamId: String?
  internal var scanProgressNames = Set<String>()
  internal var scanProgressReportedIds = Set<String>()
  internal var scanGeneration: UInt64 = 0
  internal var scanTimeout: DispatchWorkItem?
  internal var pendingConnections: [String: PocketBluetoothResult] = [:]
  internal var pendingConnectionSessions: [String: String] = [:]
  internal var pendingConnectionPeripherals: [String: CBPeripheral] = [:]
  internal var pendingConnectionGenerations: [String: UInt64] = [:]
  internal var pendingConnectWaits: [String: UInt64] = [:]
  internal var pendingConnectWaitSessions: [String: String] = [:]
  internal var pendingConnectWaitResults: [String: PocketBluetoothResult] = [:]
  internal var connectionGeneration: UInt64 = 0
  internal var connectionTimeouts: [String: DispatchWorkItem] = [:]
  internal var pendingDisconnections: [String: PocketBluetoothDisconnectRequest] = [:]
  internal struct SuspendStop {
    let id = UUID()
    let serviceUuid: String
    let characteristicUuid: String
    let writeWithResponse: Bool
    let frames: [[UInt8]]
  }
  internal var suspendStops: [String: SuspendStop] = [:]
  internal var connectedSessionByDevice: [String: String] = [:]
  // An arbitrary characteristic write can leave a device producing output.
  // Only links without such a write can passively park without a verified STOP.
  internal var connectionsWithWrites: Set<String> = []
  internal var pendingGattOperations: [String: PocketBluetoothGattOperation] = [:]
  internal var queuedGattOperations: [String: [PocketBluetoothGattOperation]] = [:]
  internal var activeGattOperationByDevice: [String: String] = [:]
  internal var nextGattOperationId: UInt64 = 0
  internal var hardwareStreams: [String: PocketBluetoothStreamState] = [:]
  internal var notificationStates: [String: PocketBluetoothNotificationState] = [:]
  internal var pendingPermissionResult: PocketBluetoothResult?
  internal var pendingPermissionSessionId: String?
  internal var permissionGeneration: UInt64 = 0
  internal var permissionTimeout: DispatchWorkItem?

  internal override init() { super.init() }

  public func setEventSink(_ sink: PocketBluetoothEventSink?) {
    main {
      self.hardwareEventSink = sink
      guard let sink else { return }
      let buffered = self.bufferedHardwareEvents
      self.bufferedHardwareEvents.removeAll(keepingCapacity: true)
      for packet in buffered { sink(packet) }
    }
  }

  public func handle(method: String, args: [String: Any] = [:], result: @escaping PocketBluetoothResult) {
    switch method {
    case "requestBlePermission":
      requestBlePermission(
        timeoutMs: args["timeoutMs"] as? Int ?? 10000,
        sessionId: args["sessionId"] as? String,
        result: result
      )
    case "startBleScan":
      let timeout = args["timeoutMs"] as? Int ?? 1600
      startBleScan(
        timeoutMs: max(250, min(timeout, 30000)), sessionId: args["sessionId"] as? String,
        scanToken: validScanToken(args["scanToken"]),
        progressStreamId: args["progressStreamId"] as? String,
        progressDeviceNames: args["progressDeviceNames"] as? [String], result: result)
    case "cancelBleScan":
      cancelBleScan(sessionId: args["sessionId"] as? String, scanToken: validScanToken(args["scanToken"]), result: result)
    case "finishBleScan":
      finishRequestedBleScan(sessionId: args["sessionId"] as? String, scanToken: validScanToken(args["scanToken"]), result: result)
    case "connectBleDevice":
      connectBleDevice(id: args["deviceId"] as? String ?? "", sessionId: args["sessionId"] as? String, result: result)
    case "disconnectBleDevice":
      disconnectBleDevice(id: args["deviceId"] as? String ?? "", sessionId: args["sessionId"] as? String, result: result)
    case "readBleCharacteristic":
      readBleCharacteristic(deviceId: args["deviceId"] as? String ?? "", serviceUuid: args["serviceUuid"] as? String ?? "", characteristicUuid: args["characteristicUuid"] as? String ?? "", sessionId: args["sessionId"] as? String, result: result)
    case "writeBleCharacteristic":
      writeBleCharacteristic(deviceId: args["deviceId"] as? String ?? "", serviceUuid: args["serviceUuid"] as? String ?? "", characteristicUuid: args["characteristicUuid"] as? String ?? "", value: args["value"] as? [Any] ?? [], withResponse: args["withResponse"] as? Bool ?? true, sessionId: args["sessionId"] as? String, result: result)
    case "startHardwareStream":
      startHardwareStream(streamId: args["streamId"] as? String ?? "", sessionId: args["sessionId"] as? String, args: args, result: result)
    case "stopHardwareStream":
      stopHardwareStream(streamId: args["streamId"] as? String ?? "", sessionId: args["sessionId"] as? String, result: result)
    case "getBleConnectionState":
      getBleConnectionState(args: args, result: result)
    case "registerBleSuspendStop":
      registerBleSuspendStop(args: args, result: result)
    case "suspendBleSession":
      guard let sessionId = args["sessionId"] as? String, !sessionId.isEmpty else {
        result(error(code: "invalid_argument", message: "Bluetooth session ID required"))
        return
      }
      disposeSession(sessionId: sessionId, preserveConnections: true, result: result)
    case "disposeSession":
      disposeSession(sessionId: args["sessionId"] as? String, result: result)
    default:
      result(error(code: "hardware_unsupported", message: "unknown Bluetooth method: \(method)"))
    }
  }

  public func dispose(result: @escaping PocketBluetoothResult = { _ in }) {
    disposeSession(sessionId: nil, result: result)
  }

  internal func requestBlePermission(
    timeoutMs: Int,
    sessionId: String?,
    result: @escaping PocketBluetoothResult
  ) {
    bleQueue.async {
      let boundedTimeout = max(500, min(timeoutMs, 30000))
      switch CBCentralManager.authorization {
      case .denied, .restricted:
        self.main { result(self.error(code: "hardware_permission_denied", message: "Bluetooth permission is denied for this app")) }
        return
      case .allowedAlways, .notDetermined:
        // Creating CBCentralManager is what causes CoreBluetooth to settle its
        // authorization/state on macOS. Even when authorization is already
        // granted, wait for that asynchronous initialization before replying.
        break
      @unknown default:
        self.main { result(self.error(code: "hardware_bluetooth_unavailable", message: "Bluetooth authorization state is unknown")) }
        return
      }
      guard self.pendingPermissionResult == nil else {
        self.main { result(self.error(code: "hardware_busy", message: "Bluetooth permission request is already running")) }
        return
      }
      self.pendingPermissionResult = result
      self.pendingPermissionSessionId = sessionId
      self.permissionGeneration &+= 1
      let generation = self.permissionGeneration
      self.permissionTimeout?.cancel()
      let timeout = DispatchWorkItem {
        guard self.permissionGeneration == generation,
              self.pendingPermissionResult != nil else { return }
        self.pendingPermissionResult = nil
        self.pendingPermissionSessionId = nil
        self.permissionTimeout = nil
        self.main { result(self.error(code: "hardware_timeout", message: "Timed out waiting for Bluetooth permission")) }
      }
      self.permissionTimeout = timeout
      guard self.ensureCentral(allowNotDetermined: true) else {
        self.pendingPermissionResult = nil
        self.pendingPermissionSessionId = nil
        self.permissionTimeout?.cancel()
        self.permissionTimeout = nil
        self.main { result(self.error(code: "hardware_permission_denied", message: "Bluetooth permission is not granted for this app")) }
        return
      }
      self.bleQueue.asyncAfter(deadline: .now() + .milliseconds(boundedTimeout), execute: timeout)
      let deadline = DispatchTime.now() + .milliseconds(boundedTimeout)
      self.waitForPermissionState(deadline: deadline, generation: generation)
    }
  }

  internal func finishPermission(_ value: [String: Any]) {
    permissionGeneration &+= 1
    permissionTimeout?.cancel()
    permissionTimeout = nil
    guard let callback = pendingPermissionResult else { return }
    pendingPermissionResult = nil
    pendingPermissionSessionId = nil
    main { callback(value) }
  }

  internal func waitForPermissionState(deadline: DispatchTime, generation: UInt64) {
    guard permissionGeneration == generation, pendingPermissionResult != nil else { return }
    waitForCentralState(until: deadline) { state in
      guard self.permissionGeneration == generation, self.pendingPermissionResult != nil else { return }
      let authorization = CBCentralManager.authorization
      switch authorization {
      case .allowedAlways:
        switch state {
        case .unsupported:
          self.finishPermission(self.error(code: "hardware_unsupported", message: "Bluetooth is unsupported on this Mac"))
        case .unauthorized:
          self.finishPermission(self.error(code: "hardware_bluetooth_unavailable", message: "Bluetooth is unavailable for this Mac"))
        case .unknown, .resetting:
          self.waitForPermissionState(deadline: deadline, generation: generation)
        default:
          // Permission is an OS authorization. Bluetooth being powered off is
          // a separate availability condition and must not make permission
          // requests time out or report denied.
          self.finishPermission([
            "ok": true,
            "permission": "hardware.bluetooth",
            "status": "granted",
            "granted": true,
            "realHardware": true,
          ])
        }
      case .denied, .restricted:
        self.finishPermission(self.error(code: "hardware_permission_denied", message: "Bluetooth permission was denied for this app"))
      case .notDetermined:
        if state == .unsupported {
          self.finishPermission(self.error(code: "hardware_unsupported", message: "Bluetooth is unsupported on this Mac"))
        } else {
          self.waitForPermissionState(deadline: deadline, generation: generation)
        }
      @unknown default:
        self.finishPermission(self.error(code: "hardware_bluetooth_unavailable", message: "Bluetooth authorization state is unknown"))
      }
    }
  }

  internal func startHardwareStream(streamId: String, sessionId: String?, args: [String: Any], result: @escaping PocketBluetoothResult) {
    guard !streamId.isEmpty, let sessionId = sessionId, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "streamId and sessionId are required")); return
    }
    guard CBCentralManager.authorization == .allowedAlways else {
      result(error(code: "hardware_permission_denied", message: "Bluetooth permission is not granted; request it through the permissions service")); return
    }
    guard let deviceId = args["deviceId"] as? String, !deviceId.isEmpty,
          let serviceUuid = args["serviceUuid"] as? String, !serviceUuid.isEmpty,
          let characteristicUuid = args["characteristicUuid"] as? String, !characteristicUuid.isEmpty else {
      result(error(code: "invalid_argument", message: "deviceId, serviceUuid, and characteristicUuid are required")); return
    }
    streamQueue.async {
      guard self.hardwareStreams[streamId] == nil else {
        self.main { result(self.error(code: "hardware_stream_exists", message: "hardware stream id is already active")) }; return
      }
      self.hardwareStreams[streamId] = PocketBluetoothStreamState(streamId: streamId, kind: "ble.notifications", sessionId: sessionId, deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid, startResult: result)
      self.bleQueue.async {
        self.prepareNotificationStream(streamId: streamId, sessionId: sessionId, deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)
      }
    }
  }

  internal func stopHardwareStream(streamId: String, sessionId: String?, result: @escaping PocketBluetoothResult) {
    guard !streamId.isEmpty, let sessionId = sessionId, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "streamId and sessionId are required")); return
    }
    streamQueue.async {
      guard let state = self.hardwareStreams[streamId] else {
        self.main { result(["ok": true, "streamId": streamId, "stopped": false]) }; return
      }
      guard state.sessionId == sessionId else {
        self.main { result(self.error(code: "hardware_owner_mismatch", message: "stream belongs to another hardware session")) }; return
      }
      self.hardwareStreams.removeValue(forKey: streamId)
      if let deviceId = state.deviceId, let serviceUuid = state.serviceUuid, let characteristicUuid = state.characteristicUuid {
        self.bleQueue.async { self.cancelNotificationStream(streamId: streamId, deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid) }
      }
      let pendingStart = state.startResult
      state.startResult = nil
      self.clearBufferedHardwareEvents(streamId: streamId)
      self.emitHardwareDone(streamId: streamId)
      if let pendingStart = pendingStart { self.main { pendingStart(self.error(code: "hardware_cancelled", message: "hardware stream was stopped before it started")) } }
      self.main { result(["ok": true, "streamId": streamId, "stopped": true]) }
    }
  }

  internal func emitHardwareEvent(streamId: String, data: Any) {
    let packet: [String: Any] = ["streamId": streamId, "data": data]
    main {
      guard let sink = self.hardwareEventSink else {
        if self.bufferedHardwareEvents.count >= self.maxBufferedHardwareEvents {
          self.bufferedHardwareEvents.removeFirst()
        }
        self.bufferedHardwareEvents.append(packet)
        return
      }
      sink(packet)
    }
  }

  internal func emitHardwareError(streamId: String, code: String, message: String) {
    let packet: [String: Any] = [
      "streamId": streamId,
      "error": ["code": code, "message": message],
    ]
    main {
      self.bufferedHardwareEvents.removeAll { "\($0["streamId"] ?? "")" == streamId }
      guard let sink = self.hardwareEventSink else {
        if self.bufferedHardwareEvents.count >= self.maxBufferedHardwareEvents {
          self.bufferedHardwareEvents.removeFirst()
        }
        self.bufferedHardwareEvents.append(packet)
        return
      }
      sink(packet)
    }
  }

  internal func emitHardwareDone(streamId: String) {
    let packet: [String: Any] = ["streamId": streamId, "done": true]
    main {
      guard let sink = self.hardwareEventSink else {
        if self.bufferedHardwareEvents.count >= self.maxBufferedHardwareEvents {
          self.bufferedHardwareEvents.removeFirst()
        }
        self.bufferedHardwareEvents.append(packet)
        return
      }
      sink(packet)
    }
  }

  internal func clearBufferedHardwareEvents(streamId: String) {
    main {
      self.bufferedHardwareEvents.removeAll { "\($0["streamId"] ?? "")" == streamId }
    }
  }
  internal func streamIsActive(streamId: String, sessionId: String) -> Bool {
    streamQueue.sync {
      guard let state = hardwareStreams[streamId] else { return false }
      return state.sessionId == sessionId
    }
  }

  internal func bindNotificationCharacteristic(
    streamId: String,
    sessionId: String,
    characteristic: CBCharacteristic
  ) -> Bool {
    streamQueue.sync {
      guard let state = hardwareStreams[streamId], state.sessionId == sessionId else {
        return false
      }
      state.characteristic = characteristic
      return true
    }
  }

  internal func prepareNotificationStream(
    streamId: String,
    sessionId: String,
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String
  ) {
    guard streamIsActive(streamId: streamId, sessionId: sessionId) else { return }
    guard CBCentralManager.authorization == .allowedAlways else {
      failHardwareStream(
        streamId: streamId,
        sessionId: sessionId,
        code: "hardware_permission_denied",
        message: "Bluetooth permission is no longer granted"
      )
      return
    }
    guard let peripheral = discovered[deviceId] else {
      failHardwareStream(
        streamId: streamId,
        sessionId: sessionId,
        code: "hardware_not_found",
        message: "device was not discovered by this host"
      )
      return
    }
    guard connectedSessionByDevice[deviceId] == sessionId,
          peripheral.state == .connected,
          let characteristic = characteristic(
            peripheral: peripheral,
            serviceUuid: serviceUuid,
            characteristicUuid: characteristicUuid
          ) else {
      failHardwareStream(
        streamId: streamId,
        sessionId: sessionId,
        code: "hardware_not_ready",
        message: "the requested BLE characteristic is not connected for this session"
      )
      return
    }
    guard characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) else {
      failHardwareStream(
        streamId: streamId,
        sessionId: sessionId,
        code: "hardware_unsupported",
        message: "the requested characteristic does not support notifications"
      )
      return
    }
    guard bindNotificationCharacteristic(
      streamId: streamId,
      sessionId: sessionId,
      characteristic: characteristic
    ) else { return }
    let key = bleOperationKey(
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid
    )
    let state = notificationStates[key] ?? {
      let value = PocketBluetoothNotificationState(
        key: key,
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        sessionId: sessionId,
        peripheral: peripheral,
        characteristic: characteristic
      )
      notificationStates[key] = value
      return value
    }()
    guard state.sessionId == sessionId,
          state.peripheral === peripheral,
          state.characteristic === characteristic else {
      failHardwareStream(
        streamId: streamId,
        sessionId: sessionId,
        code: "hardware_owner_mismatch",
        message: "notification characteristic is owned by another hardware session"
      )
      return
    }
    state.streamIds.insert(streamId)
    if state.enabled, !state.disabling {
      markNotificationStreamReady(streamId: streamId, sessionId: sessionId)
    } else if !state.enabling && !state.disabling {
      state.enabling = true
      enqueueNotificationCccd(state: state, enable: true)
    }
  }

  internal func markNotificationStreamReady(streamId: String, sessionId: String) {
    streamQueue.async {
      guard let state = self.hardwareStreams[streamId],
            state.sessionId == sessionId else { return }
      state.ready = true
      let startResult = state.startResult
      state.startResult = nil
      self.main {
        startResult?(["ok": true, "streamId": streamId, "kind": "ble.notifications", "realHardware": true])
      }
    }
  }

  internal func failHardwareStream(
    streamId: String,
    sessionId: String,
    code: String,
    message: String
  ) {
    streamQueue.async {
      guard let state = self.hardwareStreams[streamId],
            state.sessionId == sessionId else { return }
      self.hardwareStreams.removeValue(forKey: streamId)
      let startResult = state.startResult
      state.startResult = nil
      self.clearBufferedHardwareEvents(streamId: streamId)
      self.emitHardwareError(streamId: streamId, code: code, message: message)
      self.emitHardwareDone(streamId: streamId)
      self.main {
        startResult?(self.error(code: code, message: message))
      }
    }
  }

  internal func cancelNotificationStream(
    streamId: String,
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String
  ) {
    let key = bleOperationKey(
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid
    )
    guard let state = notificationStates[key] else { return }
    state.streamIds.remove(streamId)
    if state.streamIds.isEmpty {
      if state.enabling || state.disabling { return }
      if state.enabled {
        state.disabling = true
        enqueueNotificationCccd(state: state, enable: false)
      } else {
        notificationStates.removeValue(forKey: key)
      }
    }
  }

  internal func enqueueNotificationCccd(
    state: PocketBluetoothNotificationState,
    enable: Bool
  ) {
    let operation = PocketBluetoothGattOperation(
      deviceId: state.deviceId,
      key: state.key,
      id: nextGattOperationIdentifier(deviceId: state.deviceId),
      kind: enable ? .cccdEnable : .cccdDisable,
      peripheral: state.peripheral,
      characteristic: state.characteristic,
      serviceUuid: state.serviceUuid,
      characteristicUuid: state.characteristicUuid,
      sessionId: state.sessionId,
      result: nil,
      byteCount: 0,
      start: {
        state.peripheral.setNotifyValue(enable, for: state.characteristic)
      },
      completion: { value in
        self.handleNotificationCccdResult(
          state: state,
          enable: enable,
          value: value
        )
      }
    )
    enqueueGattOperation(operation)
  }

  internal func handleNotificationCccdResult(
    state: PocketBluetoothNotificationState,
    enable: Bool,
    value: [String: Any]
  ) {
    if !enable, value["ok"] as? Bool != true {
      // A failed disable leaves the peripheral's CCCD state unknown. Keeping
      // the connection alive would leak a producer (and could deliver late
      // values into a future owner), so use the same fenced device abort as a
      // GATT timeout/disconnect.
      abortGattDevice(
        deviceId: state.deviceId,
        code: "hardware_bluetooth_notification",
        message: "BLE notification disable failed"
      )
      return
    }
    if enable {
      state.enabling = false
      guard value["ok"] as? Bool == true else {
        let streamIds = Array(state.streamIds)
        state.streamIds.removeAll()
        notificationStates[state.key] = state
        state.disabling = true
        for streamId in streamIds {
          failHardwareStream(
            streamId: streamId,
            sessionId: state.sessionId,
            code: "\(value["errorCode"] ?? "hardware_bluetooth_notification")",
            message: "\(value["error"] ?? "BLE notification subscription failed")"
          )
        }
        enqueueNotificationCccd(state: state, enable: false)
        return
      }
      state.enabled = true
      if state.streamIds.isEmpty {
        state.disabling = true
        enqueueNotificationCccd(state: state, enable: false)
        return
      }
      for streamId in state.streamIds {
        markNotificationStreamReady(streamId: streamId, sessionId: state.sessionId)
      }
      return
    }
    state.disabling = false
    state.enabled = false
    if state.streamIds.isEmpty {
      notificationStates.removeValue(forKey: state.key)
    } else if !state.enabling {
      state.enabling = true
      enqueueNotificationCccd(state: state, enable: true)
    }
  }

  // MARK: - Helpers

  internal func main(_ block: @escaping () -> Void) {
    if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
  }

  internal func error(code: String, message: String) -> [String: Any] {
    ["ok": false, "errorCode": code, "error": message]
  }

  internal func disconnectReceipt(
    _ deviceId: String,
    disconnected: Bool = false,
    closeConfirmed: Bool = false,
    alreadyClosed: Bool = false,
    pendingConnectCancelled: Bool = false
  ) -> [String: Any] {
    [
      "ok": true,
      "realBle": true,
      "deviceId": deviceId,
      "disconnected": disconnected,
      "closeConfirmed": closeConfirmed,
      "alreadyClosed": alreadyClosed,
      "pendingConnectCancelled": pendingConnectCancelled,
    ]
  }

  internal func characteristicPropertyNames(_ properties: CBCharacteristicProperties) -> [String] {
    var values: [String] = []
    if properties.contains(.broadcast) { values.append("broadcast") }
    if properties.contains(.read) { values.append("read") }
    if properties.contains(.writeWithoutResponse) { values.append("writeWithoutResponse") }
    if properties.contains(.write) { values.append("write") }
    if properties.contains(.notify) { values.append("notify") }
    if properties.contains(.indicate) { values.append("indicate") }
    if properties.contains(.authenticatedSignedWrites) { values.append("authenticatedSignedWrites") }
    if properties.contains(.extendedProperties) { values.append("extendedProperties") }
    if properties.contains(.notifyEncryptionRequired) { values.append("notifyEncryptionRequired") }
    if properties.contains(.indicateEncryptionRequired) { values.append("indicateEncryptionRequired") }
    return values
  }
}

internal final class PocketBluetoothDisconnectRequest {
  let requestId: UUID
  let sessionId: String
  let peripheral: CBPeripheral
  let result: PocketBluetoothResult
  let timeout: DispatchWorkItem

  init(
    requestId: UUID,
    sessionId: String,
    peripheral: CBPeripheral,
    result: @escaping PocketBluetoothResult,
    timeout: DispatchWorkItem
  ) {
    self.requestId = requestId
    self.sessionId = sessionId
    self.peripheral = peripheral
    self.result = result
    self.timeout = timeout
  }
}

internal final class PocketBluetoothStreamState {
  let streamId: String
  let kind: String
  let sessionId: String
  let samplingHz: Double
  let deviceId: String?
  let serviceUuid: String?
  let characteristicUuid: String?
  var ready: Bool
  var characteristic: CBCharacteristic?
  var startResult: PocketBluetoothResult?
  var lastEmissionNs: UInt64 = 0

  init(
    streamId: String,
    kind: String,
    sessionId: String,
    samplingHz: Double = 10,
    deviceId: String? = nil,
    serviceUuid: String? = nil,
    characteristicUuid: String? = nil,
    ready: Bool = false,
    characteristic: CBCharacteristic? = nil,
    startResult: PocketBluetoothResult? = nil
  ) {
    self.streamId = streamId
    self.kind = kind
    self.sessionId = sessionId
    self.samplingHz = samplingHz
    self.deviceId = deviceId
    self.serviceUuid = serviceUuid
    self.characteristicUuid = characteristicUuid
    self.ready = ready
    self.characteristic = characteristic
    self.startResult = startResult
  }
}

internal enum PocketBluetoothGattOperationKind: Equatable {
  case read
  case write
  case writeWithoutResponse
  case cccdEnable
  case cccdDisable
}

internal final class PocketBluetoothNotificationState {
  let key: String
  let deviceId: String
  let serviceUuid: String
  let characteristicUuid: String
  let sessionId: String
  let peripheral: CBPeripheral
  let characteristic: CBCharacteristic
  var streamIds: Set<String> = []
  var enabled = false
  var enabling = false
  var disabling = false

  init(
    key: String,
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String,
    sessionId: String,
    peripheral: CBPeripheral,
    characteristic: CBCharacteristic
  ) {
    self.key = key
    self.deviceId = deviceId
    self.serviceUuid = serviceUuid
    self.characteristicUuid = characteristicUuid
    self.sessionId = sessionId
    self.peripheral = peripheral
    self.characteristic = characteristic
  }
}

internal final class PocketBluetoothGattOperation {
  let deviceId: String
  let key: String
  let id: String
  let kind: PocketBluetoothGattOperationKind
  let peripheral: CBPeripheral
  let characteristic: CBCharacteristic
  let serviceUuid: String
  let characteristicUuid: String
  let sessionId: String
  let result: PocketBluetoothResult?
  let start: () -> Void
  let completion: (([String: Any]) -> Void)?
  let immediateResult: [String: Any]?
  var timeout: DispatchWorkItem?
  let byteCount: Int

  init(
    deviceId: String,
    key: String,
    id: String,
    kind: PocketBluetoothGattOperationKind,
    peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    serviceUuid: String,
    characteristicUuid: String,
    sessionId: String,
    result: PocketBluetoothResult?,
    byteCount: Int,
    start: @escaping () -> Void,
    completion: (([String: Any]) -> Void)? = nil,
    immediateResult: [String: Any]? = nil
  ) {
    self.deviceId = deviceId
    self.key = key
    self.id = id
    self.kind = kind
    self.peripheral = peripheral
    self.characteristic = characteristic
    self.serviceUuid = serviceUuid
    self.characteristicUuid = characteristicUuid
    self.sessionId = sessionId
    self.result = result
    self.byteCount = byteCount
    self.start = start
    self.completion = completion
    self.immediateResult = immediateResult
  }
}
