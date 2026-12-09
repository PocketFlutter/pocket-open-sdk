import CoreBluetooth
import Foundation

extension PocketBluetoothCore {
  public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    let id = peripheral.identifier.uuidString
    guard pendingConnectionPeripherals[id] === peripheral else {
      peripheral.delegate = nil
      return
    }
    if let error = error {
      finishConnection(id: id, value: self.error(code: "hardware_bluetooth_services", message: error.localizedDescription))
      return
    }
    let services = peripheral.services ?? []
    let maxWithResp = peripheral.maximumWriteValueLength(for: .withResponse)
    let maxWithoutResp = peripheral.maximumWriteValueLength(for: .withoutResponse)
    let mtu = max(maxWithResp, maxWithoutResp) + 3
    if services.isEmpty {
      finishConnection(id: id, value: [
        "ok": true,
        "realBle": true,
        "device": id,
        "state": "connected",
        "mtu": mtu,
        "maxWriteLength": maxWithoutResp,
        "maxWriteWithResponseLength": maxWithResp,
        "maxWriteWithoutResponseLength": maxWithoutResp,
        "services": [],
        "serviceUuids": [],
      ])
      return
    }
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didDiscoverCharacteristicsFor service: CBService,
    error: Error?
  ) {
    let id = peripheral.identifier.uuidString
    guard pendingConnectionPeripherals[id] === peripheral else {
      peripheral.delegate = nil
      return
    }
    if let error = error {
      finishConnection(id: id, value: self.error(code: "hardware_bluetooth_characteristics", message: error.localizedDescription))
      return
    }
    guard let services = peripheral.services,
          services.allSatisfy({ $0.characteristics != nil }) else {
      return
    }
    let serviceValues: [[String: Any]] = services.map { item in
      let characteristics: [[String: Any]] = (item.characteristics ?? []).map { characteristic in
        [
          "uuid": characteristic.uuid.uuidString,
          "properties": characteristicPropertyNames(characteristic.properties),
          "canRead": characteristic.properties.contains(.read),
          "canWrite": characteristic.properties.contains(.write),
          "canWriteWithoutResponse": characteristic.properties.contains(.writeWithoutResponse),
          "canNotify": characteristic.properties.contains(.notify),
          "canIndicate": characteristic.properties.contains(.indicate),
          "notifying": characteristic.isNotifying,
        ]
      }
      return [
        "uuid": item.uuid.uuidString,
        "characteristics": characteristics,
      ]
    }
    let maxWithResp = peripheral.maximumWriteValueLength(for: .withResponse)
    let maxWithoutResp = peripheral.maximumWriteValueLength(for: .withoutResponse)
    let mtu = max(maxWithResp, maxWithoutResp) + 3
    finishConnection(id: id, value: [
      "ok": true,
      "realBle": true,
      "device": id,
      "state": "connected",
      "mtu": mtu,
      "maxWriteLength": maxWithoutResp,
      "maxWriteWithResponseLength": maxWithResp,
      "maxWriteWithoutResponseLength": maxWithoutResp,
      "services": serviceValues,
      "serviceUuids": services.map { $0.uuid.uuidString },
    ])
  }

  internal func characteristic(
    peripheral: CBPeripheral,
    serviceUuid: String,
    characteristicUuid: String
  ) -> CBCharacteristic? {
    guard let service = peripheral.services?.first(where: {
      $0.uuid.uuidString.caseInsensitiveCompare(serviceUuid) == .orderedSame
    }) else { return nil }
    return service.characteristics?.first(where: {
      $0.uuid.uuidString.caseInsensitiveCompare(characteristicUuid) == .orderedSame
    })
  }

  internal func sameCharacteristic(
    _ lhs: CBCharacteristic?,
    _ rhs: CBCharacteristic
  ) -> Bool {
    guard let lhs = lhs else { return false }
    return lhs === rhs
  }

  internal func bleOperationKey(
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String
  ) -> String {
    "\(deviceId.lowercased())|\(serviceUuid.lowercased())|\(characteristicUuid.lowercased())"
  }

  internal func enqueueGattOperation(_ operation: PocketBluetoothGattOperation) {
    let deviceId = operation.deviceId
    if activeGattOperationByDevice[deviceId] != nil {
      queuedGattOperations[deviceId, default: []].append(operation)
      return
    }
    startGattOperation(operation)
  }

  internal func startGattOperation(_ operation: PocketBluetoothGattOperation) {
    let deviceId = operation.deviceId
    activeGattOperationByDevice[deviceId] = operation.id
    pendingGattOperations[operation.id] = operation
    if operation.kind == .write || operation.kind == .writeWithoutResponse {
      let writeType: CBCharacteristicWriteType = operation.kind == .write
        ? .withResponse
        : .withoutResponse
      let maximumLength = operation.peripheral.maximumWriteValueLength(for: writeType)
      guard operation.byteCount <= maximumLength else {
        finishGattOperation(
          id: operation.id,
          value: self.error(
            code: "invalid_argument",
            message: "BLE write value exceeds the peripheral maximum of \(maximumLength) bytes"
          )
        )
        return
      }
      if operation.kind == .writeWithoutResponse,
         !operation.peripheral.canSendWriteWithoutResponse {
        finishGattOperation(
          id: operation.id,
          value: self.error(
            code: "hardware_busy",
            message: "BLE peripheral is not ready for a write without response; retry later"
          )
        )
        return
      }
    }
    operation.start()
    if let immediateResult = operation.immediateResult {
      finishGattOperation(id: operation.id, value: immediateResult)
      return
    }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      // Cancellation of a DispatchWorkItem is cooperative. The timeout may
      // already be dequeued after a normal callback completed this operation;
      // it must not abort a newer operation on the same peripheral.
      guard self.activeGattOperationByDevice[operation.deviceId] == operation.id,
            self.pendingGattOperations[operation.id] != nil else { return }
      self.abortGattDevice(
        deviceId: operation.deviceId,
        code: "hardware_timeout",
        message: "BLE characteristic operation timed out"
      )
    }
    operation.timeout = timeout
    bleQueue.asyncAfter(deadline: .now() + 10, execute: timeout)
  }

  internal func startNextGattOperation(for deviceId: String) {
    guard activeGattOperationByDevice[deviceId] == nil,
          var queue = queuedGattOperations.removeValue(forKey: deviceId),
          !queue.isEmpty else { return }
    let next = queue.removeFirst()
    if !queue.isEmpty { queuedGattOperations[deviceId] = queue }
    startGattOperation(next)
  }

  internal func nextGattOperationIdentifier(deviceId: String) -> String {
    nextGattOperationId &+= 1
    return "\(deviceId.lowercased())#\(nextGattOperationId)"
  }

  internal func activeGattOperation(
    deviceId: String,
    peripheral: CBPeripheral,
    characteristic: CBCharacteristic,
    serviceUuid: String,
    characteristicUuid: String,
    kind: PocketBluetoothGattOperationKind
  ) -> PocketBluetoothGattOperation? {
    guard let id = activeGattOperationByDevice[deviceId],
          let operation = pendingGattOperations[id],
          operation.peripheral === peripheral,
          operation.characteristic === characteristic,
          operation.kind == kind,
          operation.serviceUuid.caseInsensitiveCompare(serviceUuid) == .orderedSame,
          operation.characteristicUuid.caseInsensitiveCompare(characteristicUuid) == .orderedSame else {
      return nil
    }
    return operation
  }

  internal func finishGattOperation(
    id: String,
    value: [String: Any],
    advance: Bool = true
  ) {
    guard let operation = pendingGattOperations.removeValue(forKey: id) else { return }
    operation.timeout?.cancel()
    operation.timeout = nil
    if activeGattOperationByDevice[operation.deviceId] == id {
      activeGattOperationByDevice.removeValue(forKey: operation.deviceId)
    }
    operation.completion?(value)
    if let result = operation.result {
      main { result(value) }
    }
    if advance {
      startNextGattOperation(for: operation.deviceId)
    }
  }

  internal func abortGattDevice(
    deviceId: String,
    code: String,
    message: String,
    cancelPeripheral: Bool = true
  ) {
    let failure = error(code: code, message: message)
    var operations: [PocketBluetoothGattOperation] = []
    if let activeId = activeGattOperationByDevice.removeValue(forKey: deviceId),
       let operation = pendingGattOperations.removeValue(forKey: activeId) {
      operations.append(operation)
    }
    operations.append(contentsOf: queuedGattOperations.removeValue(forKey: deviceId) ?? [])
    let notificationKeys = notificationStates.keys.filter {
      $0.hasPrefix("\(deviceId.lowercased())|")
    }
    for key in notificationKeys {
      notificationStates.removeValue(forKey: key)
    }
    for operation in operations {
      operation.timeout?.cancel()
      operation.timeout = nil
      // A CCCD completion reconciles the desired notification state and may
      // enqueue another CCCD operation. During an abort that state has
      // already been removed and every stream has been failed below; invoking
      // the old completion would resurrect a producer after timeout or
      // disconnect. Read/write operations have no producer-side completion.
      if operation.kind != .cccdEnable && operation.kind != .cccdDisable {
        operation.completion?(failure)
      }
      if let result = operation.result {
        main { result(failure) }
      }
    }
    let peripheral = operations.first?.peripheral ?? discovered[deviceId]
    if let peripheral = peripheral {
      // Detach before canceling (or before leaving a Bluetooth-unavailable
      // state) so callbacks from the invalidated operation cannot be
      // delivered to a later operation on this peripheral.
      peripheral.delegate = nil
      if cancelPeripheral && (peripheral.state == .connected || peripheral.state == .connecting) {
        central?.cancelPeripheralConnection(peripheral)
      }
    }
    connectedSessionByDevice.removeValue(forKey: deviceId)
    connectionsWithWrites.remove(deviceId)
    suspendStops.removeValue(forKey: deviceId)
    streamQueue.async {
      let ids = self.hardwareStreams.values
        .filter { $0.deviceId?.caseInsensitiveCompare(deviceId) == .orderedSame }
        .map { $0.streamId }
      for id in ids {
        guard let state = self.hardwareStreams.removeValue(forKey: id) else { continue }
        let pendingStart = state.startResult
        state.startResult = nil
        self.emitHardwareError(streamId: id, code: code, message: message)
        self.emitHardwareDone(streamId: id)
        self.main {
          pendingStart?(failure)
        }
      }
    }
  }

  internal func readBleCharacteristic(
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String,
    sessionId: String?,
    result: @escaping PocketBluetoothResult
  ) {
    guard !deviceId.isEmpty, !serviceUuid.isEmpty, !characteristicUuid.isEmpty,
          let sessionId = sessionId, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "deviceId, serviceUuid, characteristicUuid, and sessionId are required"))
      return
    }
    guard CBCentralManager.authorization == .allowedAlways else {
      result(error(
        code: "hardware_permission_denied",
        message: "Bluetooth permission is not granted; request it through the permissions service"
      ))
      return
    }
    bleQueue.async {
      guard let peripheral = self.discovered[deviceId], peripheral.state == .connected else {
        self.main { result(self.error(code: "hardware_not_ready", message: "BLE device is not connected")) }
        return
      }
      guard self.connectedSessionByDevice[deviceId] == sessionId else {
        self.main { result(self.error(code: "hardware_owner_mismatch", message: "device is owned by another hardware session")) }
        return
      }
      guard let characteristic = self.characteristic(
        peripheral: peripheral,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid
      ) else {
        self.main { result(self.error(code: "hardware_not_found", message: "BLE characteristic was not discovered")) }
        return
      }
      guard characteristic.properties.contains(.read) else {
        self.main { result(self.error(code: "hardware_unsupported", message: "BLE characteristic is not readable")) }
        return
      }
      let key = self.bleOperationKey(
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid
      )
      if characteristic.isNotifying || self.notificationStates[key]?.streamIds.isEmpty == false {
        self.main {
          result(self.error(
            code: "hardware_busy",
            message: "BLE reads are unavailable while notifications are active for this characteristic"
          ))
        }
        return
      }
      let operation = PocketBluetoothGattOperation(
        deviceId: deviceId,
        key: key,
        id: self.nextGattOperationIdentifier(deviceId: deviceId),
        kind: .read,
        peripheral: peripheral,
        characteristic: characteristic,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        sessionId: sessionId,
        result: result,
        byteCount: 0,
        start: { peripheral.readValue(for: characteristic) }
      )
      self.enqueueGattOperation(operation)
    }
  }

  internal func writeBleCharacteristic(
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String,
    value: [Any],
    withResponse: Bool,
    sessionId: String?,
    result: @escaping PocketBluetoothResult
  ) {
    guard !deviceId.isEmpty, !serviceUuid.isEmpty, !characteristicUuid.isEmpty,
          let sessionId = sessionId, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "deviceId, serviceUuid, characteristicUuid, and sessionId are required"))
      return
    }
    var bytes: [UInt8] = []
    for item in value {
      guard let number = item as? NSNumber,
            number.doubleValue.isFinite,
            number.doubleValue.rounded() == number.doubleValue,
            number.intValue >= 0,
            number.intValue <= 255 else {
        result(error(code: "invalid_argument", message: "value must contain only bytes between 0 and 255"))
        return
      }
      bytes.append(UInt8(number.intValue))
    }
    guard bytes.count <= 512 else {
      result(error(code: "invalid_argument", message: "value must not exceed 512 bytes"))
      return
    }
    guard CBCentralManager.authorization == .allowedAlways else {
      result(error(
        code: "hardware_permission_denied",
        message: "Bluetooth permission is not granted; request it through the permissions service"
      ))
      return
    }
    bleQueue.async {
      guard let peripheral = self.discovered[deviceId], peripheral.state == .connected else {
        self.main { result(self.error(code: "hardware_not_ready", message: "BLE device is not connected")) }
        return
      }
      guard self.connectedSessionByDevice[deviceId] == sessionId else {
        self.main { result(self.error(code: "hardware_owner_mismatch", message: "device is owned by another hardware session")) }
        return
      }
      guard let characteristic = self.characteristic(
        peripheral: peripheral,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid
      ) else {
        self.main { result(self.error(code: "hardware_not_found", message: "BLE characteristic was not discovered")) }
        return
      }
      let property: CBCharacteristicProperties = withResponse ? .write : .writeWithoutResponse
      guard characteristic.properties.contains(property) else {
        self.main { result(self.error(code: "hardware_unsupported", message: "BLE characteristic does not support the requested write mode")) }
        return
      }
      let key = self.bleOperationKey(
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid
      )
      if withResponse {
        let operation = PocketBluetoothGattOperation(
          deviceId: deviceId,
          key: key,
        id: self.nextGattOperationIdentifier(deviceId: deviceId),
        kind: .write,
        peripheral: peripheral,
        characteristic: characteristic,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
          sessionId: sessionId,
          result: result,
          byteCount: bytes.count,
          start: { [weak owner = self] in
            owner?.connectionsWithWrites.insert(deviceId)
            peripheral.writeValue(Data(bytes), for: characteristic, type: .withResponse)
          }
        )
        self.enqueueGattOperation(operation)
      } else {
        let operation = PocketBluetoothGattOperation(
          deviceId: deviceId,
          key: key,
          id: self.nextGattOperationIdentifier(deviceId: deviceId),
          kind: .writeWithoutResponse,
          peripheral: peripheral,
          characteristic: characteristic,
          serviceUuid: serviceUuid,
          characteristicUuid: characteristicUuid,
          sessionId: sessionId,
          result: result,
          byteCount: bytes.count,
          start: { [weak owner = self] in
            owner?.connectionsWithWrites.insert(deviceId)
            peripheral.writeValue(Data(bytes), for: characteristic, type: .withoutResponse)
          },
          immediateResult: [
            "ok": true,
            "realBle": true,
            "deviceId": deviceId,
            "serviceUuid": serviceUuid,
            "characteristicUuid": characteristicUuid,
            "bytesWritten": bytes.count,
            "written": true,
            "withResponse": false,
          ]
        )
        self.enqueueGattOperation(operation)
      }
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let serviceUuid = characteristic.service?.uuid.uuidString ?? ""
    let characteristicUuid = characteristic.uuid.uuidString
    if let error = error {
      if let operation = activeGattOperation(
        deviceId: deviceId,
        peripheral: peripheral,
        characteristic: characteristic,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        kind: .read
      ) {
        finishGattOperation(
          id: operation.id,
          value: self.error(code: "hardware_bluetooth_read", message: error.localizedDescription)
        )
        // This callback was consumed by the serialized read. CoreBluetooth
        // uses the same delegate method for notifications, so do not also
        // tear down a notification stream for a read error on this
        // characteristic.
        return
      }
      failNotificationStreams(
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        characteristic: characteristic,
        code: "hardware_bluetooth_notification",
        message: error.localizedDescription
      )
      return
    }
    // A read result is consumed only while a matching read operation is
    // active and carries the exact CBCharacteristic object that was passed to
    // readValue. Once no read matches, only a ready notification stream bound
    // to that same characteristic object may receive this callback. This is
    // the explicit read/notify policy for CoreBluetooth's shared delegate
    // method; a notification can never complete a read operation.
    if let operation = activeGattOperation(
       deviceId: deviceId,
       peripheral: peripheral,
       characteristic: characteristic,
       serviceUuid: serviceUuid,
       characteristicUuid: characteristicUuid,
       kind: .read
    ),
       operation.sessionId == connectedSessionByDevice[deviceId],
       let data = characteristic.value {
      finishGattOperation(id: operation.id, value: [
        "ok": true,
        "realBle": true,
        "device": deviceId,
        "deviceId": deviceId,
        "serviceUuid": serviceUuid,
        "characteristicUuid": characteristicUuid,
        "value": data.map { Int($0) },
      ])
    }
    guard let data = characteristic.value else { return }
    streamQueue.async {
      let states = self.hardwareStreams.values.filter {
        $0.kind == "ble.notifications" &&
          $0.ready &&
          $0.deviceId?.caseInsensitiveCompare(deviceId) == .orderedSame &&
          $0.serviceUuid?.caseInsensitiveCompare(serviceUuid) == .orderedSame &&
          $0.characteristicUuid?.caseInsensitiveCompare(characteristicUuid) == .orderedSame &&
          self.sameCharacteristic($0.characteristic, characteristic) &&
          $0.sessionId == self.connectedSessionByDevice[deviceId]
      }
      let value = data.map { Int($0) }
      for state in states {
        self.emitHardwareEvent(streamId: state.streamId, data: [
          "realBle": true,
            "device": deviceId,
          "deviceId": deviceId,
          "serviceUuid": serviceUuid,
          "characteristicUuid": characteristicUuid,
          "value": value,
          "timestampMs": Int(Date().timeIntervalSince1970 * 1000),
        ])
      }
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didWriteValueFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    guard let operation = activeGattOperation(
      deviceId: deviceId,
      peripheral: peripheral,
      characteristic: characteristic,
      serviceUuid: characteristic.service?.uuid.uuidString ?? "",
      characteristicUuid: characteristic.uuid.uuidString,
      kind: .write
    ) else { return }
    if let error = error {
      finishGattOperation(id: operation.id, value: self.error(code: "hardware_bluetooth_write", message: error.localizedDescription))
    } else {
      finishGattOperation(id: operation.id, value: [
        "ok": true,
        "realBle": true,
        "device": peripheral.identifier.uuidString,
        "deviceId": peripheral.identifier.uuidString,
        "serviceUuid": characteristic.service?.uuid.uuidString ?? "",
        "characteristicUuid": characteristic.uuid.uuidString,
        "bytesWritten": operation.byteCount,
        "written": true,
        "withResponse": true,
      ])
    }
  }

  public func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    let deviceId = peripheral.identifier.uuidString
    let serviceUuid = characteristic.service?.uuid.uuidString ?? ""
    let characteristicUuid = characteristic.uuid.uuidString
    if let operation = activeGattOperation(
      deviceId: deviceId,
      peripheral: peripheral,
      characteristic: characteristic,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid,
      kind: .cccdEnable
    ) {
      if let error = error {
        finishGattOperation(
          id: operation.id,
          value: self.error(code: "hardware_bluetooth_notification", message: error.localizedDescription)
        )
      } else if characteristic.isNotifying {
        finishGattOperation(id: operation.id, value: ["ok": true])
      } else {
        finishGattOperation(
          id: operation.id,
          value: self.error(code: "hardware_bluetooth_notification", message: "BLE notification subscription was rejected")
        )
      }
      return
    }
    if let operation = activeGattOperation(
      deviceId: deviceId,
      peripheral: peripheral,
      characteristic: characteristic,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid,
      kind: .cccdDisable
    ) {
      if let error = error {
        finishGattOperation(
          id: operation.id,
          value: self.error(code: "hardware_bluetooth_notification", message: error.localizedDescription)
        )
      } else if !characteristic.isNotifying {
        finishGattOperation(id: operation.id, value: ["ok": true])
      } else {
        finishGattOperation(
          id: operation.id,
          value: self.error(code: "hardware_bluetooth_notification", message: "BLE notification disable was rejected")
        )
      }
      return
    }
    if error != nil || !characteristic.isNotifying {
      failNotificationStreams(
        deviceId: deviceId,
        serviceUuid: serviceUuid,
        characteristicUuid: characteristicUuid,
        characteristic: characteristic,
        code: "hardware_bluetooth_notification",
        message: error?.localizedDescription ?? "BLE notification subscription was rejected"
      )
    }
  }

  internal func failNotificationStreams(
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String,
    characteristic: CBCharacteristic? = nil,
    code: String,
    message: String
  ) {
    let key = bleOperationKey(
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid
    )
    let ids = streamQueue.sync {
      hardwareStreams.values.filter {
        $0.kind == "ble.notifications" &&
          $0.deviceId?.caseInsensitiveCompare(deviceId) == .orderedSame &&
          $0.serviceUuid?.caseInsensitiveCompare(serviceUuid) == .orderedSame &&
          $0.characteristicUuid?.caseInsensitiveCompare(characteristicUuid) == .orderedSame &&
          characteristic == nil || self.sameCharacteristic($0.characteristic, characteristic!)
      }.map { $0.streamId }
    }
    let notificationSessionId = notificationStates[key]?.sessionId
    if let state = notificationStates[key] {
      state.streamIds.subtract(ids)
      if state.streamIds.isEmpty {
        if state.enabling || state.disabling {
          // The in-flight operation will reconcile the empty desired set.
        } else if state.enabled {
          state.disabling = true
          enqueueNotificationCccd(state: state, enable: false)
        } else {
          notificationStates.removeValue(forKey: key)
        }
      }
    }
    for id in ids {
      failHardwareStream(
        streamId: id,
        sessionId: notificationSessionId ?? connectedSessionByDevice[deviceId] ?? "",
        code: code,
        message: message
      )
    }
  }
}
