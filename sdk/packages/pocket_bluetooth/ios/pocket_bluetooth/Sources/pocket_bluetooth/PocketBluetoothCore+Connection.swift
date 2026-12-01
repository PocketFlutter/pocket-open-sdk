import CoreBluetooth
import Foundation

extension PocketBluetoothCore {
  internal func ensureCentral(allowNotDetermined: Bool = false) -> Bool {
    let authorization = CBCentralManager.authorization
    guard authorization == .allowedAlways || (allowNotDetermined && authorization == .notDetermined) else { return false }
    if central == nil {
      centralState = .unknown
      central = CBCentralManager(delegate: self, queue: bleQueue)
    } else {
      centralState = central?.state ?? .unknown
    }
    return true
  }

  internal var isCentralStateUnsettled: Bool {
    let state = central?.state ?? centralState
    return state == .unknown || state == .resetting || CBCentralManager.authorization == .notDetermined
  }

  /// Wait for the asynchronous first CBCentralManager delegate update. A
  /// powered-off adapter is a settled state and is returned to the caller so
  /// it can be reported as unavailable; `.unknown`/`.resetting` are not.
  internal func waitForCentralState(until deadline: DispatchTime, completion: @escaping (CBManagerState) -> Void) {
    let state = self.central?.state ?? self.centralState
    if !isCentralStateUnsettled || state == .unauthorized || state == .unsupported {
      completion(state)
      return
    }
    if DispatchTime.now().uptimeNanoseconds >= deadline.uptimeNanoseconds {
      completion(state)
      return
    }
    nextCentralStateWaiterId &+= 1
    let waiterId = nextCentralStateWaiterId
    let generation = centralStateGeneration
    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      guard let index = self.centralStateWaiters.firstIndex(where: { $0.id == waiterId }) else { return }
      let waiter = self.centralStateWaiters.remove(at: index)
      guard self.centralStateGeneration == generation else {
        waiter.completion(.unknown)
        return
      }
      waiter.completion(self.central?.state ?? .unknown)
    }
    centralStateWaiters.append(
      CentralStateWaiter(id: waiterId, timeout: timeout, completion: completion)
    )
    bleQueue.asyncAfter(deadline: deadline, execute: timeout)
  }

  internal func startBleScan(
    timeoutMs: Int,
    sessionId: String?,
    scanToken: String?,
    progressStreamId: String?,
    progressDeviceNames: [String]?,
    result: @escaping PocketBluetoothResult
  ) {
    bleQueue.async {
      guard self.ensureCentral(allowNotDetermined: true) else {
        self.main {
          result(self.error(
            code: "hardware_permission_denied",
            message: "Bluetooth permission is not granted; request it through the permissions service"
          ))
        }
        return
      }
      guard self.central != nil else {
        self.main { result(self.error(code: "hardware_unsupported", message: "Bluetooth manager is unavailable")) }
        return
      }
      guard self.pendingScanResult == nil else {
        self.main { result(self.error(code: "hardware_busy", message: "Bluetooth scan is already running")) }
        return
      }
      // Reserve the result slot before waiting for the initial state so a
      // session dispose can revoke this operation without leaving the caller
      // hanging. No scan starts until the actual delegate state is poweredOn.
      self.scanGeneration &+= 1
      let generation = self.scanGeneration
      self.pendingScanResult = result
      self.pendingScanSessionId = sessionId
      self.pendingScanToken = scanToken
      if let id = progressStreamId, !id.isEmpty, id.count <= 256,
         let names = progressDeviceNames, !names.isEmpty, names.count <= 16,
         names.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 64 })
      {
        self.scanProgressStreamId = id
        self.scanProgressNames = Set(names)
      }
      let waitTimeoutMs = CBCentralManager.authorization == .notDetermined
        ? max(timeoutMs, 15000)
        : timeoutMs
      if self.isCentralStateUnsettled {
        self.waitForCentralState(until: .now() + .milliseconds(waitTimeoutMs)) { state in
          guard self.pendingScanResult != nil, self.scanGeneration == generation else { return }
          self.beginBleScan(with: state, timeoutMs: timeoutMs, generation: generation, result: result)
        }
      } else {
        self.beginBleScan(
          with: self.central?.state ?? self.centralState,
          timeoutMs: timeoutMs,
          generation: generation,
          result: result
        )
      }
    }
  }

  internal func beginBleScan(
    with state: CBManagerState,
    timeoutMs: Int,
    generation: UInt64,
    result: @escaping PocketBluetoothResult
  ) {
    guard state == .poweredOn, let central = self.central else {
      let code: String
      switch state {
      case .unauthorized: code = "hardware_permission_denied"
      case .unsupported: code = "hardware_unsupported"
      case .poweredOff: code = "hardware_bluetooth_powered_off"
      default:
        let auth = CBCentralManager.authorization
        code = (auth == .denied || auth == .restricted)
          ? "hardware_permission_denied"
          : "hardware_bluetooth_unavailable"
      }
      self.scanGeneration &+= 1
      self.pendingScanResult = nil
      self.pendingScanSessionId = nil
      self.pendingScanToken = nil
      self.resetScanProgress()
      self.main { result(self.error(code: code, message: "Bluetooth is not powered on")) }
      return
    }
    self.discovered.removeAll()
    self.discoveredInfo.removeAll()
    central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    let timeout = DispatchWorkItem { self.finishBleScan(generation: generation) }
    self.scanTimeout = timeout
    self.bleQueue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: timeout)
  }

  internal func resetScanProgress() {
    scanProgressStreamId = nil
    scanProgressNames.removeAll(keepingCapacity: true)
    scanProgressReportedIds.removeAll(keepingCapacity: true)
  }

  internal func validScanToken(_ value: Any?) -> String? {
    guard let token = value as? String,
      token.range(of: "[A-Za-z0-9_-]{1,64}", options: .regularExpression) == token.startIndex..<token.endIndex
    else { return nil }
    return token
  }

  internal func cancelBleScan(sessionId: String?, scanToken: String?, result: @escaping PocketBluetoothResult) {
    guard let sessionId = sessionId, !sessionId.isEmpty, let scanToken = scanToken else {
      result(error(code: "invalid_argument", message: "sessionId and scanToken are required"))
      return
    }
    bleQueue.async {
      guard let callback = self.pendingScanResult,
        self.pendingScanSessionId == sessionId, self.pendingScanToken == scanToken
      else {
        self.main { result(["ok": true, "realBle": true, "scanToken": scanToken, "cancelled": false]) }
        return
      }
      self.scanGeneration &+= 1
      self.central?.stopScan()
      self.scanTimeout?.cancel()
      self.scanTimeout = nil
      self.pendingScanResult = nil
      self.pendingScanSessionId = nil
      self.pendingScanToken = nil
      self.resetScanProgress()
      self.main {
        callback(self.error(code: "hardware_bluetooth_scan_cancelled", message: "Bluetooth scan cancelled"))
        result(["ok": true, "realBle": true, "scanToken": scanToken, "cancelled": true])
      }
    }
  }

  internal func finishRequestedBleScan(sessionId: String?, scanToken: String?, result: @escaping PocketBluetoothResult) {
    guard let sessionId, !sessionId.isEmpty, let scanToken else {
      result(error(code: "invalid_argument", message: "sessionId and scanToken are required"))
      return
    }
    bleQueue.async {
      let matches = self.pendingScanResult != nil &&
        self.pendingScanSessionId == sessionId && self.pendingScanToken == scanToken &&
        self.central?.state == .poweredOn && self.central?.isScanning == true
      if matches {
        // Use the same terminal as the timeout so the original scan returns
        // its canonical device snapshot and the retained peripherals survive.
        self.finishBleScan(generation: self.scanGeneration)
      }
      self.main { result(["ok": true, "realBle": true, "scanToken": scanToken, "finished": matches]) }
    }
  }

  internal func finishBleScan(generation: UInt64? = nil) {
    if let generation = generation, generation != scanGeneration { return }
    central?.stopScan()
    scanTimeout?.cancel()
    guard let callback = pendingScanResult else {
      pendingScanSessionId = nil
      pendingScanToken = nil
      resetScanProgress()
      scanTimeout = nil
      return
    }
    pendingScanResult = nil
    pendingScanSessionId = nil
    pendingScanToken = nil
    resetScanProgress()
    scanTimeout = nil
    let devices = discoveredInfo.values.sorted { "\($0["id"] ?? "")" < "\($1["id"] ?? "")" }
    main {
      callback(["ok": true, "realBle": true, "state": "poweredOn", "devices": devices])
    }
  }

  internal func connectBleDevice(
    id: String,
    sessionId: String?,
    result: @escaping PocketBluetoothResult
  ) {
    guard !id.isEmpty else {
      result(error(code: "invalid_argument", message: "deviceId must not be empty"))
      return
    }
    bleQueue.async {
      guard self.ensureCentral(allowNotDetermined: true) else {
        self.main {
          result(self.error(
            code: "hardware_permission_denied",
            message: "Bluetooth permission is not granted; request it through the permissions service"
          ))
        }
        return
      }
      func startConnect(with state: CBManagerState) {
        guard state == .poweredOn else {
          let code: String
          switch state {
          case .unauthorized: code = "hardware_permission_denied"
          case .unsupported: code = "hardware_unsupported"
          case .poweredOff: code = "hardware_bluetooth_powered_off"
          default:
            let auth = CBCentralManager.authorization
            code = (auth == .denied || auth == .restricted)
              ? "hardware_permission_denied"
              : "hardware_bluetooth_unavailable"
          }
          self.main { result(self.error(code: code, message: "Bluetooth is not powered on")) }
          return
        }
        guard let peripheral = self.discovered[id] else {
          self.main { result(self.error(code: "hardware_not_found", message: "device was not discovered by this host")) }
          return
        }
        if self.pendingDisconnections[id] != nil {
          self.main { result(self.error(code: "hardware_busy", message: "Bluetooth disconnect is still pending")) }
          return
        }
        if self.connectedSessionByDevice[id] == nil && self.pendingConnections[id] == nil && peripheral.state == .connected {
          self.main { result(self.error(code: "hardware_busy", message: "Bluetooth device is still connected by the native host")) }
          return
        }
        if let owner = self.connectedSessionByDevice[id], owner != sessionId {
          self.main { result(self.error(code: "hardware_owner_mismatch", message: "device is owned by another hardware session")) }
          return
        }
        guard self.pendingConnections[id] == nil, self.pendingConnectWaits[id] == nil else {
          self.main { result(self.error(code: "hardware_busy", message: "connection is already pending")) }
          return
        }
        self.connectionGeneration &+= 1
        let generation = self.connectionGeneration
        self.pendingConnections[id] = result
        self.pendingConnectionSessions[id] = sessionId ?? "legacy"
        self.pendingConnectionPeripherals[id] = peripheral
        self.pendingConnectionGenerations[id] = generation
        peripheral.delegate = self
        self.central?.connect(peripheral, options: nil)
        let timeout = DispatchWorkItem {
          // DispatchWorkItem cancellation is cooperative; verify that this
          // timeout still owns the same connection attempt before touching the
          // peripheral or completing a result slot reused by a later attempt.
          guard self.pendingConnectionGenerations[id] == generation,
                self.pendingConnectionPeripherals[id] === peripheral,
                self.pendingConnections[id] != nil else { return }
          peripheral.delegate = nil
          self.central?.cancelPeripheralConnection(peripheral)
          self.finishConnection(
            id: id,
            value: self.error(code: "hardware_timeout", message: "Bluetooth connection timed out"),
            generation: generation
          )
        }
        self.connectionTimeouts[id] = timeout
        self.bleQueue.asyncAfter(deadline: .now() + 15, execute: timeout)
      }
      guard self.pendingConnections[id] == nil, self.pendingConnectWaits[id] == nil else {
        self.main { result(self.error(code: "hardware_busy", message: "connection is already pending")) }
        return
      }
      if self.isCentralStateUnsettled {
        self.connectionGeneration &+= 1
        let waitGeneration = self.connectionGeneration
        let expectedSession = sessionId ?? "legacy"
        self.pendingConnectWaits[id] = waitGeneration
        self.pendingConnectWaitSessions[id] = expectedSession
        self.pendingConnectWaitResults[id] = result
        self.waitForCentralState(until: .now() + .seconds(15)) { settledState in
          guard self.pendingConnectWaits[id] == waitGeneration,
                self.pendingConnectWaitSessions[id] == expectedSession else { return }
          self.pendingConnectWaits.removeValue(forKey: id)
          self.pendingConnectWaitSessions.removeValue(forKey: id)
          self.pendingConnectWaitResults.removeValue(forKey: id)
          startConnect(with: settledState)
        }
      } else {
        startConnect(with: self.central?.state ?? self.centralState)
      }
    }
  }

  internal func finishConnection(id: String, value: [String: Any], generation: UInt64? = nil) {
    if let generation = generation, pendingConnectionGenerations[id] != generation { return }
    pendingConnectWaits.removeValue(forKey: id)
    pendingConnectWaitSessions.removeValue(forKey: id)
    pendingConnectWaitResults.removeValue(forKey: id)
    connectionTimeouts[id]?.cancel()
    connectionTimeouts.removeValue(forKey: id)
    guard let callback = pendingConnections.removeValue(forKey: id) else { return }
    let sessionId = pendingConnectionSessions.removeValue(forKey: id)
    pendingConnectionPeripherals.removeValue(forKey: id)
    pendingConnectionGenerations.removeValue(forKey: id)
    if value["ok"] as? Bool == true, let sessionId = sessionId {
      connectedSessionByDevice[id] = sessionId
    }
    main { callback(value) }
  }

  internal func disconnectBleDevice(
    id: String,
    sessionId: String?,
    result: @escaping PocketBluetoothResult
  ) {
    guard !id.isEmpty, let sessionId = sessionId, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "deviceId and sessionId are required"))
      return
    }
    bleQueue.async {
      let pendingOwner = self.pendingConnectionSessions[id] ?? self.pendingConnectWaitSessions[id]
      let activeOwner = self.connectedSessionByDevice[id]
      if let owner = activeOwner, owner != sessionId {
        self.main { result(self.error(code: "hardware_owner_mismatch", message: "Bluetooth device is owned by another session")) }
        return
      }
      if let owner = pendingOwner, owner != sessionId {
        self.main { result(self.error(code: "hardware_owner_mismatch", message: "Bluetooth connection attempt is owned by another session")) }
        return
      }
      if let pending = self.pendingDisconnections[id] {
        let value = pending.sessionId == sessionId
          ? self.error(code: "hardware_busy", message: "Bluetooth disconnect is already pending")
          : self.error(code: "hardware_owner_mismatch", message: "Bluetooth device is owned by another hardware session")
        self.main { result(value) }
        return
      }

      guard activeOwner != nil else {
        if self.pendingConnectWaits[id] != nil {
          let waitCallback = self.pendingConnectWaitResults.removeValue(forKey: id)
          self.pendingConnectWaits.removeValue(forKey: id)
          self.pendingConnectWaitSessions.removeValue(forKey: id)
          if let waitCallback = waitCallback {
            self.main {
              waitCallback(self.error(code: "hardware_cancelled", message: "Bluetooth connection was cancelled by disconnect"))
            }
          }
          self.main { result(self.disconnectReceipt(id, pendingConnectCancelled: true)) }
        } else if pendingOwner != nil {
          let peripheral = self.pendingConnectionPeripherals[id]
          let generation = self.pendingConnectionGenerations[id]
          peripheral?.delegate = nil
          if let peripheral = peripheral {
            self.central?.cancelPeripheralConnection(peripheral)
          }
          self.finishConnection(
            id: id,
            value: self.error(code: "hardware_cancelled", message: "Bluetooth connection was cancelled by disconnect"),
            generation: generation
          )
          self.main { result(self.disconnectReceipt(id, pendingConnectCancelled: true)) }
        } else {
          self.main { result(self.disconnectReceipt(id, alreadyClosed: true)) }
        }
        return
      }

      guard let peripheral = self.discovered[id] else {
        self.main { result(self.error(code: "hardware_not_found", message: "device was not discovered by this host")) }
        return
      }
      guard peripheral.state == .connected || peripheral.state == .connecting else {
        self.abortGattDevice(
          deviceId: id,
          code: "hardware_bluetooth_disconnected",
          message: "Bluetooth connection was already closed",
          cancelPeripheral: false
        )
        self.main { result(self.disconnectReceipt(id, alreadyClosed: true)) }
        return
      }

      let requestId = UUID()
      let timeout = DispatchWorkItem {
        guard let pending = self.pendingDisconnections[id], pending.requestId == requestId else { return }
        self.pendingDisconnections.removeValue(forKey: id)
        self.abortGattDevice(
          deviceId: id,
          code: "hardware_timeout",
          message: "Bluetooth disconnect was not confirmed"
        )
        self.main { result(self.error(code: "hardware_timeout", message: "Bluetooth disconnect was not confirmed")) }
      }
      self.pendingDisconnections[id] = PocketBluetoothDisconnectRequest(
        requestId: requestId,
        sessionId: sessionId,
        peripheral: peripheral,
        result: result,
        timeout: timeout
      )
      self.abortGattDevice(
        deviceId: id,
        code: "hardware_cancelled",
        message: "Bluetooth GATT work was cancelled by disconnect",
        cancelPeripheral: false
      )
      self.central?.cancelPeripheralConnection(peripheral)
      self.bleQueue.asyncAfter(deadline: .now() + 12, execute: timeout)
    }
  }

  public func centralManagerDidUpdateState(_ central: CBCentralManager) {
    centralState = central.state
    let authorization = CBCentralManager.authorization
    if central.state != .unknown && central.state != .resetting &&
       (authorization != .notDetermined || central.state == .unauthorized || central.state == .unsupported) {
      let waiters = centralStateWaiters
      centralStateWaiters.removeAll()
      for waiter in waiters {
        waiter.timeout.cancel()
        waiter.completion(central.state)
      }
    }
    if (central.state == .poweredOn || central.state == .poweredOff),
       authorization == .allowedAlways,
       pendingPermissionResult != nil {
      // The permission result is independent from adapter availability. In
      // particular, poweredOff still means the user granted this app access.
      finishPermission(["ok": true, "permission": "hardware.bluetooth", "status": "granted", "granted": true, "realHardware": true])
    } else if central.state == .unauthorized || CBCentralManager.authorization == .denied || CBCentralManager.authorization == .restricted {
      if pendingPermissionResult != nil {
        finishPermission(error(code: "hardware_permission_denied", message: "Bluetooth permission was denied for this app"))
      }
    } else if central.state == .unsupported {
      if pendingPermissionResult != nil {
        finishPermission(error(code: "hardware_unsupported", message: "Bluetooth is unsupported on this Mac"))
      }
    }
    // A pending scan is completed with a structured error if Bluetooth turns
    // off while it is running (or while it is waiting for the first state);
    // unknown/resetting must remain pending until the delegate settles.
    guard central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported else { return }
    let code: String
    switch central.state {
    case .unauthorized: code = "hardware_permission_denied"
    case .unsupported: code = "hardware_unsupported"
    default: code = "hardware_bluetooth_unavailable"
    }
    if pendingScanResult != nil {
      scanGeneration &+= 1
      scanTimeout?.cancel()
      scanTimeout = nil
      let callback = pendingScanResult
      pendingScanResult = nil
      pendingScanSessionId = nil
      pendingScanToken = nil
      resetScanProgress()
      let scanCode = central.state == .poweredOff ? "hardware_bluetooth_powered_off" : code
      main { callback?(self.error(code: scanCode, message: "Bluetooth became unavailable")) }
    }
    let pendingConnectionIds = Array(pendingConnections.keys)
    for id in pendingConnectionIds {
      if let peripheral = discovered[id] {
        peripheral.delegate = nil
        central.cancelPeripheralConnection(peripheral)
      }
      finishConnection(
        id: id,
        value: self.error(code: code, message: "Bluetooth became unavailable")
      )
    }
    let pendingDisconnectIds = Array(pendingDisconnections.keys)
    for id in pendingDisconnectIds {
      guard let request = pendingDisconnections.removeValue(forKey: id) else { continue }
      request.timeout.cancel()
      main { request.result(self.error(code: code, message: "Bluetooth became unavailable")) }
    }
    var deviceIds = Set(connectedSessionByDevice.keys)
    deviceIds.formUnion(activeGattOperationByDevice.keys)
    deviceIds.formUnion(queuedGattOperations.keys)
    for deviceId in deviceIds {
      abortGattDevice(
        deviceId: deviceId,
        code: code,
        message: "Bluetooth became unavailable",
        cancelPeripheral: false
      )
    }
  }

  public func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    let id = peripheral.identifier.uuidString
    discovered[id] = peripheral
    // A callback without a local name can retain a name seen in this scan.
    let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
    let previousName = discoveredInfo[id]?["name"] as? String
    let name = advertisedName.flatMap { $0.isEmpty ? nil : $0 }
      ?? previousName.flatMap { $0.isEmpty ? nil : $0 }
      ?? peripheral.name
      ?? ""
    var info: [String: Any] = [
      "id": id,
      "name": name,
      "rssi": RSSI.intValue,
    ]
    // CoreBluetooth exposes manufacturer data without the AD length/type
    // bytes. Preserve this exact payload for the JS TFTC resolver; the host
    // must not interpret or normalize the vendor protocol here.
    if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
      info["manufacturerData"] = Array(data)
    }
    discoveredInfo[id] = info
    if central.isScanning, pendingScanResult != nil, let streamId = scanProgressStreamId,
       let name = info["name"] as? String, scanProgressNames.contains(name),
       scanProgressReportedIds.insert(id).inserted
    {
      emitHardwareEvent(streamId: streamId, data: ["device": info])
    }
  }

  public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    let id = peripheral.identifier.uuidString
    guard pendingConnectionPeripherals[id] === peripheral else {
      peripheral.delegate = nil
      return
    }
    peripheral.delegate = self
    peripheral.discoverServices(nil)
  }

  public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    let id = peripheral.identifier.uuidString
    guard pendingConnectionPeripherals[id] === peripheral else {
      peripheral.delegate = nil
      return
    }
    finishConnection(id: id, value: self.error(code: "hardware_bluetooth_connect", message: error?.localizedDescription ?? "Bluetooth connection failed"))
  }

  public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    let deviceId = peripheral.identifier.uuidString
    if connectedSessionByDevice[deviceId] != nil { bleSuspendLog.notice("native_disconnect callback") }
    let message = error?.localizedDescription ?? "Bluetooth peripheral disconnected"
    guard pendingConnectionPeripherals[deviceId] === peripheral ||
          connectedSessionByDevice[deviceId] != nil ||
          pendingDisconnections[deviceId]?.peripheral === peripheral ||
          activeGattOperationByDevice[deviceId] != nil else {
      peripheral.delegate = nil
      return
    }
    if pendingConnections[deviceId] != nil {
      finishConnection(
        id: deviceId,
        value: self.error(code: "hardware_bluetooth_disconnected", message: message)
      )
    }
    peripheral.delegate = nil
    self.abortGattDevice(
      deviceId: deviceId,
      code: "hardware_bluetooth_disconnected",
      message: message,
      cancelPeripheral: false
    )
    if let disconnect = pendingDisconnections[deviceId], disconnect.peripheral === peripheral {
      pendingDisconnections.removeValue(forKey: deviceId)
      disconnect.timeout.cancel()
      main {
        disconnect.result(self.disconnectReceipt(deviceId, disconnected: true, closeConfirmed: true))
      }
    }
  }


  internal func disposeSession(
    sessionId: String?,
    preserveConnections: Bool = false,
    result: @escaping PocketBluetoothResult
  ) {
    bleQueue.async {
      let ownsPermission = sessionId == nil || self.pendingPermissionSessionId == sessionId
      if ownsPermission, let callback = self.pendingPermissionResult {
        self.pendingPermissionResult = nil
        self.pendingPermissionSessionId = nil
        self.permissionGeneration &+= 1
        self.permissionTimeout?.cancel()
        self.permissionTimeout = nil
        self.main { callback(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) }
      }
      if sessionId == nil {
        // Invalidate state waits before clearing the manager. Their callbacks
        // will observe the generation change and cannot resurrect a scan or
        // permission request after teardown.
        self.centralStateGeneration &+= 1
        let waiters = self.centralStateWaiters
        self.centralStateWaiters.removeAll()
        for waiter in waiters {
          waiter.timeout.cancel()
          waiter.completion(.unknown)
        }
      }
      let ownsScan = sessionId == nil || self.pendingScanSessionId == sessionId
      if ownsScan {
        self.scanGeneration &+= 1
        self.central?.stopScan()
        self.scanTimeout?.cancel()
        self.scanTimeout = nil
        self.pendingScanSessionId = nil
        self.pendingScanToken = nil
        self.resetScanProgress()
        if let callback = self.pendingScanResult {
          self.pendingScanResult = nil
          self.main { callback(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) }
        }
      }
      let pendingWaits = self.pendingConnectWaits.filter { id, _ in
        sessionId == nil || self.pendingConnectWaitSessions[id] == sessionId
      }
      for (id, _) in pendingWaits {
        let waitCallback = self.pendingConnectWaitResults.removeValue(forKey: id)
        self.pendingConnectWaits.removeValue(forKey: id)
        self.pendingConnectWaitSessions.removeValue(forKey: id)
        if let waitCallback = waitCallback {
          self.main { waitCallback(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) }
        }
      }
      let pending = self.pendingConnections.filter { id, _ in sessionId == nil || self.pendingConnectionSessions[id] == sessionId }
      for (id, callback) in pending {
        if let peripheral = self.discovered[id] {
          peripheral.delegate = nil
          self.central?.cancelPeripheralConnection(peripheral)
        }
        self.main { callback(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) }
        self.pendingConnectionSessions.removeValue(forKey: id)
        self.pendingConnectionPeripherals.removeValue(forKey: id)
        self.pendingConnectionGenerations.removeValue(forKey: id)
        self.connectionTimeouts[id]?.cancel()
        self.connectionTimeouts.removeValue(forKey: id)
        self.pendingConnections.removeValue(forKey: id)
      }
      let disconnectIds = self.pendingDisconnections.compactMap { id, request in
        sessionId == nil || request.sessionId == sessionId ? id : nil
      }
      for id in disconnectIds {
        guard let request = self.pendingDisconnections.removeValue(forKey: id) else { continue }
        request.timeout.cancel()
        self.main { request.result(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) }
      }
      var ownedDeviceIds = Set(self.connectedSessionByDevice.compactMap { id, owner in (sessionId == nil || owner == sessionId) ? id : nil })
      for (deviceId, operationId) in self.activeGattOperationByDevice {
        if let operation = self.pendingGattOperations[operationId], sessionId == nil || operation.sessionId == sessionId { ownedDeviceIds.insert(deviceId) }
      }
      for (deviceId, operations) in self.queuedGattOperations {
        if operations.contains(where: { sessionId == nil || $0.sessionId == sessionId }) { ownedDeviceIds.insert(deviceId) }
      }
      let stopWork = DispatchGroup()
      for deviceId in ownedDeviceIds {
        if preserveConnections, let sessionId, self.ownedConnectedPeripheral(deviceId, sessionId) != nil,
           !disconnectIds.contains(deviceId) {
          // Keep any in-flight CoreBluetooth acknowledgment in its original
          // slot. Remove queued guest work before it can be sent on resume.
          let queued = self.queuedGattOperations.removeValue(forKey: deviceId) ?? []
          let keep = queued.filter { $0.sessionId != sessionId || $0.kind == .cccdDisable }
          if !keep.isEmpty { self.queuedGattOperations[deviceId] = keep }
          for operation in queued where operation.sessionId == sessionId && operation.kind != .cccdDisable {
            let failure = self.error(code: "plugin_revoked", message: "Bluetooth session suspended")
            if operation.kind != .cccdEnable { operation.completion?(failure) }
            if let callback = operation.result { self.main { callback(failure) } }
          }
          if !self.connectionsWithWrites.contains(deviceId) {
            bleSuspendLog.notice("park idle_link")
            continue
          }
          if let stop = self.suspendStops[deviceId] {
            stopWork.enter()
            self.stopBeforeParking(deviceId: deviceId, sessionId: sessionId, stop: stop) { stopWork.leave() }
            continue
          }
          bleSuspendLog.notice("park no_registered_stop")
        } else if preserveConnections {
          bleSuspendLog.notice("park link_unavailable")
        }
        self.abortGattDevice(deviceId: deviceId, code: "plugin_revoked", message: "Bluetooth session disposed")
      }
      self.streamQueue.async {
        let ids = self.hardwareStreams.values.filter { sessionId == nil || $0.sessionId == sessionId }.map { $0.streamId }
        for id in ids {
          guard let state = self.hardwareStreams.removeValue(forKey: id) else { continue }
          if let deviceId = state.deviceId, let serviceUuid = state.serviceUuid, let characteristicUuid = state.characteristicUuid {
            self.cancelNotificationStream(streamId: id, deviceId: deviceId, serviceUuid: serviceUuid, characteristicUuid: characteristicUuid)
          }
          let pendingStart = state.startResult
          state.startResult = nil
          self.clearBufferedHardwareEvents(streamId: id)
          self.emitHardwareDone(streamId: id)
          if let pendingStart = pendingStart { self.main { pendingStart(self.error(code: "plugin_revoked", message: "Bluetooth session disposed")) } }
        }
        if sessionId == nil {
          // A global dispose is the helper/plugin lifecycle boundary. Detach
          // the delegate before releasing the manager and discard all
          // discovered/connection/GATT ownership caches so a later helper
          // instance starts from a clean CoreBluetooth state.
          self.central?.stopScan()
          self.central?.delegate = nil
          self.central = nil
          self.centralState = .unknown
          self.discovered.removeAll()
          self.discoveredInfo.removeAll()
          self.connectedSessionByDevice.removeAll()
          self.connectionsWithWrites.removeAll()
          self.suspendStops.removeAll()
          self.pendingConnections.removeAll()
          self.pendingConnectionSessions.removeAll()
          self.pendingConnectionPeripherals.removeAll()
          self.pendingConnectionGenerations.removeAll()
          self.pendingConnectWaits.removeAll()
          self.pendingConnectWaitSessions.removeAll()
          self.pendingConnectWaitResults.removeAll()
          self.connectionTimeouts.values.forEach { $0.cancel() }
          self.connectionTimeouts.removeAll()
          self.pendingGattOperations.values.forEach { $0.timeout?.cancel() }
          self.pendingGattOperations.removeAll()
          self.queuedGattOperations.removeAll()
          self.activeGattOperationByDevice.removeAll()
          self.notificationStates.removeAll()
          self.bufferedHardwareEvents.removeAll()
        }
        stopWork.notify(queue: .main) {
          result(["ok": true, preserveConnections ? "suspended" : "disposed": true])
        }
      }
    }
  }
}
