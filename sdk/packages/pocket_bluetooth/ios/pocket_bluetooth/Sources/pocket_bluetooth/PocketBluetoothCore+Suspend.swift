import CoreBluetooth
import Foundation
import OSLog

internal let bleSuspendLog = Logger(subsystem: "com.pocketnexus.pocket.bluetooth", category: "Suspend")

internal func canonicalBleSuspendUuid(_ value: String) -> String {
  let uuid = value.lowercased()
  let bluetoothBase = "-0000-1000-8000-00805f9b34fb"
  switch uuid.count {
  case 4: return "0000" + uuid + bluetoothBase
  case 8: return uuid + bluetoothBase
  default: return uuid
  }
}

extension PocketBluetoothCore {
  internal func ownedConnectedPeripheral(_ deviceId: String, _ sessionId: String) -> CBPeripheral? {
    guard centralState == .poweredOn, CBCentralManager.authorization == .allowedAlways,
          connectedSessionByDevice[deviceId] == sessionId,
          pendingDisconnections[deviceId] == nil,
          let peripheral = discovered[deviceId], peripheral.state == .connected else { return nil }
    return peripheral
  }

  internal func getBleConnectionState(args: [String: Any], result: @escaping PocketBluetoothResult) {
    guard let deviceId = args["deviceId"] as? String, !deviceId.isEmpty,
          let sessionId = args["sessionId"] as? String, !sessionId.isEmpty else {
      result(error(code: "invalid_argument", message: "Bluetooth device and session IDs required"))
      return
    }
    bleQueue.async {
      if self.connectedSessionByDevice[deviceId] == sessionId,
         self.centralState == .unknown || self.centralState == .resetting {
        self.main { result(self.error(code: "hardware_state_pending", message: "Bluetooth state is settling")) }
        return
      }
      let connected = self.ownedConnectedPeripheral(deviceId, sessionId) != nil
      if !connected { bleSuspendLog.notice("connection_state lost") }
      self.main { result(["ok": true, "realBle": true, "deviceId": deviceId, "connected": connected]) }
    }
  }

  internal func registerBleSuspendStop(args: [String: Any], result: @escaping PocketBluetoothResult) {
    guard let deviceId = args["deviceId"] as? String,
          let sessionId = args["sessionId"] as? String,
          let serviceUuid = args["serviceUuid"] as? String,
          let characteristicUuid = args["characteristicUuid"] as? String,
          let writeWithResponse = args["writeWithResponse"] as? Bool,
          let values = args["frames"] as? [[Int]], (1...2).contains(values.count),
          values.allSatisfy({ (1...32).contains($0.count) && $0.allSatisfy { (0...255).contains($0) } }) else {
      result(error(code: "invalid_argument", message: "Invalid bounded Bluetooth suspend STOP recipe"))
      return
    }
    bleQueue.async {
      let property: CBCharacteristicProperties = writeWithResponse ? .write : .writeWithoutResponse
      guard let peripheral = self.ownedConnectedPeripheral(deviceId, sessionId),
            let service = peripheral.services?.first(where: {
              canonicalBleSuspendUuid($0.uuid.uuidString) == canonicalBleSuspendUuid(serviceUuid)
            }),
            let characteristic = service.characteristics?.first(where: {
              canonicalBleSuspendUuid($0.uuid.uuidString) == canonicalBleSuspendUuid(characteristicUuid)
            }),
            characteristic.properties.contains(property) else {
        bleSuspendLog.notice("stop_registration target_unavailable")
        self.main { result(self.error(code: "hardware_not_ready", message: "BLE suspend STOP target unavailable")) }
        return
      }
      self.suspendStops[deviceId] = SuspendStop(
        serviceUuid: service.uuid.uuidString, characteristicUuid: characteristic.uuid.uuidString,
        writeWithResponse: writeWithResponse, frames: values.map { $0.map(UInt8.init) }
      )
      bleSuspendLog.notice("stop_registration accepted")
      self.main { result(["ok": true, "registered": true]) }
    }
  }

  internal func stopBeforeParking(
    deviceId: String, sessionId: String, stop: SuspendStop, done: @escaping () -> Void
  ) {
    // Only its exact registered link can be stopped or disconnected. In
    // particular, a timeout from an old suspension cannot close a new link.
    var finished = false
    func complete(_ accepted: Bool) {
      guard !finished else { return }
      finished = true
      defer { done() }
      guard suspendStops[deviceId]?.id == stop.id, connectedSessionByDevice[deviceId] == sessionId else { return }
      if accepted {
        bleSuspendLog.notice("park stop_accepted")
        connectionsWithWrites.remove(deviceId)
      } else {
        abortGattDevice(deviceId: deviceId, code: "plugin_revoked", message: "BLE suspend STOP unconfirmed")
      }
    }
    let deadline = DispatchWorkItem {
      bleSuspendLog.notice("park stop_timed_out")
      complete(false)
    }
    bleQueue.asyncAfter(deadline: .now() + 1.5, execute: deadline)
    func send(_ index: Int) {
      guard !finished, suspendStops[deviceId]?.id == stop.id,
            ownedConnectedPeripheral(deviceId, sessionId) != nil else {
        deadline.cancel()
        complete(false)
        return
      }
      if index == stop.frames.count {
        deadline.cancel()
        complete(true)
        return
      }
      writeBleCharacteristic(
        deviceId: deviceId, serviceUuid: stop.serviceUuid, characteristicUuid: stop.characteristicUuid,
        value: stop.frames[index].map { Int($0) }, withResponse: stop.writeWithResponse, sessionId: sessionId
      ) { response in
        self.bleQueue.async {
          guard !finished else { return }
          if response["ok"] as? Bool == true,
             response["realBle"] as? Bool == true,
             response["written"] as? Bool == true,
             response["deviceId"] as? String == deviceId,
             response["withResponse"] as? Bool == stop.writeWithResponse,
             response["bytesWritten"] as? Int == stop.frames[index].count,
             (response["serviceUuid"] as? String)?.caseInsensitiveCompare(stop.serviceUuid) == .orderedSame,
             (response["characteristicUuid"] as? String)?.caseInsensitiveCompare(stop.characteristicUuid) == .orderedSame {
            send(index + 1)
          } else if !stop.writeWithResponse, response["errorCode"] as? String == "hardware_busy" {
            // The CoreBluetooth backpressure guard rejected this write
            // before sending. Retry only that frame under the same deadline.
            self.bleQueue.asyncAfter(deadline: .now() + .milliseconds(40)) { send(index) }
          } else {
            bleSuspendLog.notice("park stop_rejected")
            deadline.cancel()
            complete(false)
          }
        }
      }
    }
    send(0)
  }
}
