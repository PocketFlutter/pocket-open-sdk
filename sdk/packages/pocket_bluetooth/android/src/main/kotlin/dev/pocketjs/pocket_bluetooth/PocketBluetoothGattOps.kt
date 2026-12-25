package dev.pocketjs.pocket_bluetooth

import dev.pocketjs.pocket_bluetooth.PocketBluetoothPlugin.NotificationKey
import dev.pocketjs.pocket_bluetooth.PocketBluetoothPlugin.NotificationStream
import dev.pocketjs.pocket_bluetooth.PocketBluetoothPlugin.NotificationState
import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque
import java.util.LinkedHashMap
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap


internal fun PocketBluetoothPlugin.parseBleIdentity(
    args: Map<String, Any?>,
    requireSession: Boolean = true,
): BleIdentity? {
    val sessionId = normalizeSessionId(args["sessionId"])
    val deviceId = args["deviceId"] as? String
    val serviceUuid = args["serviceUuid"] as? String
    val characteristicUuid = args["characteristicUuid"] as? String
    if (requireSession && sessionId == null) return null
    if (deviceId.isNullOrBlank() || serviceUuid.isNullOrBlank() || characteristicUuid.isNullOrBlank()) {
        return null
    }
    try {
        UUID.fromString(serviceUuid)
        UUID.fromString(characteristicUuid)
    } catch (_: IllegalArgumentException) {
        return null
    }
    return BleIdentity(
        sessionId = sessionId ?: "",
        deviceId = deviceId,
        serviceUuid = serviceUuid.lowercase(Locale.US),
        characteristicUuid = characteristicUuid.lowercase(Locale.US),
    )
}

internal fun PocketBluetoothPlugin.connectionFor(
    identity: BleIdentity,
    result: MethodChannel.Result,
): PocketGattConnection? {
    val connection = activeGattConnections[identity.deviceId]
    if (connection == null) {
        result.success(error("hardware_not_ready", "Bluetooth device is not connected"))
        return null
    }
    if (!connection.ownerMatches(identity.sessionId)) {
        result.success(error("hardware_owner_mismatch", "Bluetooth device is owned by another session"))
        return null
    }
    return connection
}

internal fun PocketBluetoothPlugin.readBleCharacteristic(args: Map<String, Any?>, result: MethodChannel.Result) {
    val identity = parseBleIdentity(args)
    if (identity == null) {
        result.success(error("invalid_argument", "sessionId, deviceId, serviceUuid and characteristicUuid are required and must be valid"))
        return
    }
    val connection = connectionFor(identity, result) ?: return
    if (!connection.canRead(identity.serviceUuid, identity.characteristicUuid)) {
        result.success(error("hardware_bluetooth_characteristic", "Bluetooth characteristic is not readable"))
        return
    }
    connection.enqueueRead(identity.serviceUuid, identity.characteristicUuid) { operation ->
        when (operation) {
            is PocketGattConnection.OperationResult.Success -> result.success(
                ok(
                    "realBle" to true,
                    "device" to identity.deviceId,
                    "deviceId" to identity.deviceId,
                    "serviceUuid" to identity.serviceUuid,
                    "characteristicUuid" to identity.characteristicUuid,
                    "value" to (operation.value ?: ByteArray(0)).unsignedBytes(),
                    "bytesRead" to (operation.value ?: ByteArray(0)).size,
                ),
            )
            is PocketGattConnection.OperationResult.Failure -> result.success(
                error(operation.code, operation.message),
            )
        }
    }
}

internal fun PocketBluetoothPlugin.writeBleCharacteristic(args: Map<String, Any?>, result: MethodChannel.Result) {
    val identity = parseBleIdentity(args)
    if (identity == null) {
        result.success(error("invalid_argument", "sessionId, deviceId, serviceUuid and characteristicUuid are required and must be valid"))
        return
    }
    val rawValue = args["value"]
    val bytes = when (rawValue) {
        is List<*> -> {
            val converted = ByteArray(rawValue.size)
            rawValue.forEachIndexed { index, value ->
                val number = value as? Number
                if (number == null || number.toDouble() != number.toInt().toDouble() || number.toInt() !in 0..255) {
                    result.success(error("invalid_argument", "value must contain only integers from 0 to 255"))
                    return
                }
                converted[index] = number.toInt().toByte()
            }
            converted
        }
        else -> {
            result.success(error("invalid_argument", "value must be an array of bytes"))
            return
        }
    }
    if (bytes.size > 512) {
        result.success(error("invalid_argument", "value must not exceed 512 bytes"))
        return
    }
    val withResponse = when (val raw = args["withResponse"]) {
        null -> true
        is Boolean -> raw
        else -> {
            result.success(error("invalid_argument", "withResponse must be a boolean"))
            return
        }
    }
    val connection = connectionFor(identity, result) ?: return
    if (!connection.canWrite(identity.serviceUuid, identity.characteristicUuid, withResponse)) {
        result.success(
            error(
                "hardware_bluetooth_characteristic",
                if (withResponse) "Bluetooth characteristic does not support writes" else "Bluetooth characteristic does not support no-response writes",
            ),
        )
        return
    }
    connection.enqueueWrite(
        identity.serviceUuid,
        identity.characteristicUuid,
        bytes,
        withResponse,
    ) { operation ->
        when (operation) {
            is PocketGattConnection.OperationResult.Success -> result.success(
                ok(
                    "realBle" to true,
                    "device" to identity.deviceId,
                    "deviceId" to identity.deviceId,
                    "serviceUuid" to identity.serviceUuid,
                    "characteristicUuid" to identity.characteristicUuid,
                    "written" to true,
                    "bytesWritten" to bytes.size,
                    "withResponse" to withResponse,
                ),
            )
            is PocketGattConnection.OperationResult.Failure -> result.success(
                error(operation.code, operation.message),
            )
        }
    }
}

internal fun PocketBluetoothPlugin.startBleNotificationStream(
    args: Map<String, Any?>,
    streamId: String,
    sessionId: String,
    result: MethodChannel.Result,
) {
    val identity = parseBleIdentity(args) ?: run {
        result.success(error("invalid_argument", "sessionId, deviceId, serviceUuid and characteristicUuid are required and must be valid"))
        return
    }
    if (identity.sessionId != sessionId) {
        result.success(error("invalid_argument", "sessionId is inconsistent"))
        return
    }
    if (notificationStreams.containsKey(streamId)) {
        result.success(error("hardware_busy", "streamId is already active"))
        return
    }
    val connection = connectionFor(identity, result) ?: return
    val enableValue = connection.notificationEnableValue(identity.serviceUuid, identity.characteristicUuid)
    if (enableValue == null) {
        result.success(error("hardware_bluetooth_characteristic", "Bluetooth characteristic does not support notifications or indications"))
        return
    }
    val key = NotificationKey(identity.deviceId, identity.serviceUuid, identity.characteristicUuid)
    val previousState = notificationStates[key]
    if (previousState != null && previousState.connection !== connection) {
        failNotificationState(
            previousState,
            "hardware_bluetooth_disconnected",
            "Bluetooth connection was replaced",
        )
    }
    val state = notificationStates[key] ?: NotificationState(key, connection, enableValue).also {
        notificationStates[key] = it
    }
    val stream = NotificationStream(streamId, sessionId, key, connection)
    notificationStreams[streamId] = stream
    state.disableRequested = false
    state.streamIds[streamId] = result
    if (state.configured && !state.disableQueued) {
        state.streamIds[streamId] = null
        result.success(ok("streamId" to streamId, "kind" to "ble.notifications", "started" to true, "realHardware" to true))
        return
    }
    if (!state.enableQueued) {
        state.enableQueued = true
        connection.enqueueDescriptorWrite(
            identity.serviceUuid,
            identity.characteristicUuid,
            enableValue,
            enable = true,
        ) { operation ->
            finishNotificationConfiguration(state, enabling = true, operation = operation)
        }
    }
}

internal fun PocketBluetoothPlugin.finishNotificationConfiguration(
    state: NotificationState,
    enabling: Boolean,
    operation: PocketGattConnection.OperationResult,
) {
    // A stopped/disposed stream may have been replaced with a new stream
    // using the same id before this native callback reaches the main
    // handler.  A stale state callback must not touch that replacement.
    if (notificationStates[state.key] !== state) return
    if (enabling) state.enableQueued = false else state.disableQueued = false
    val success = operation is PocketGattConnection.OperationResult.Success
    if (!success) {
        val failure = operation as PocketGattConnection.OperationResult.Failure
        failNotificationState(state, failure.code, failure.message)
        return
    }
    if (enabling) {
        state.configured = true
        val streamIds = state.streamIds.keys.toList()
        streamIds.forEach { streamId ->
            val pending = state.streamIds[streamId]
            if (pending != null) {
                state.streamIds[streamId] = null
                pending.success(ok("streamId" to streamId, "kind" to "ble.notifications", "started" to true, "realHardware" to true))
            }
        }
        if (state.disableRequested || state.streamIds.isEmpty()) {
            requestNotificationDisable(state)
        }
    } else {
        state.configured = false
        if (state.streamIds.isEmpty()) {
            notificationStates.remove(state.key, state)
        } else if (!state.enableQueued) {
            state.disableRequested = false
            state.enableQueued = true
            state.connection.enqueueDescriptorWrite(
                state.key.serviceUuid,
                state.key.characteristicUuid,
                state.enableValue,
                enable = true,
            ) { next ->
                finishNotificationConfiguration(state, enabling = true, operation = next)
            }
        }
    }
}

internal fun PocketBluetoothPlugin.failNotificationState(state: NotificationState, code: String, message: String) {
    if (notificationStates[state.key] !== state) return
    state.enableQueued = false
    state.disableQueued = false
    state.disableRequested = false
    val streamIds = state.streamIds.keys.toList()
    streamIds.forEach { streamId ->
        val pending = state.streamIds.remove(streamId)
        pending?.success(error(code, message))
        notificationStreams.remove(streamId)
        emitStreamErrorAndDone(streamId, code, message)
    }
    notificationStates.remove(state.key, state)
}

internal fun PocketBluetoothPlugin.requestNotificationDisable(state: NotificationState) {
    if (state.streamIds.isNotEmpty()) return
    state.disableRequested = true
    if (state.enableQueued || state.disableQueued) return
    if (!state.configured) {
        notificationStates.remove(state.key, state)
        state.disableRequested = false
        return
    }
    enqueueNotificationDisable(state)
}

internal fun PocketBluetoothPlugin.enqueueNotificationDisable(state: NotificationState) {
    if (state.disableQueued) return
    if (state.enableQueued) {
        state.disableRequested = true
        return
    }
    if (!state.configured) {
        notificationStates.remove(state.key, state)
        state.disableRequested = false
        return
    }
    state.disableRequested = true
    state.disableQueued = true
    state.connection.enqueueDescriptorWrite(
        state.key.serviceUuid,
        state.key.characteristicUuid,
        BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE,
        enable = false,
    ) { operation ->
        finishNotificationConfiguration(state, enabling = false, operation = operation)
    }
}

internal fun PocketBluetoothPlugin.handleBleNotification(
    deviceId: String,
    serviceUuid: String,
    characteristicUuid: String,
    value: ByteArray,
) {
    val key = NotificationKey(
        deviceId,
        serviceUuid.lowercase(Locale.US),
        characteristicUuid.lowercase(Locale.US),
    )
    val state = notificationStates[key] ?: return
    state.streamIds.keys.toList().forEach { streamId ->
        emitHardwareEvent(
            mapOf(
                "streamId" to streamId,
                "data" to mapOf(
                    "realBle" to true,
                    "deviceId" to deviceId,
                    "serviceUuid" to key.serviceUuid,
                    "characteristicUuid" to key.characteristicUuid,
                    "value" to value.unsignedBytes(),
                    "timestampMs" to System.currentTimeMillis(),
                ),
            ),
        )
    }
}

internal fun PocketBluetoothPlugin.stopBleNotificationStream(
    streamId: String,
    sessionId: String,
    result: MethodChannel.Result,
) {
    val stream = notificationStreams[streamId]
    if (stream == null) {
        result.success(ok("streamId" to streamId, "stopped" to false))
        return
    }
    if (stream.sessionId != sessionId) {
        result.success(error("hardware_owner_mismatch", "stream is owned by another session"))
        return
    }
    notificationStreams.remove(streamId)
    val state = notificationStates[stream.key]
    val pendingStart = state?.streamIds?.remove(streamId)
    pendingStart?.success(error("hardware_cancelled", "hardware stream was stopped before it started"))
    emitStreamDone(streamId)
    if (state != null && state.streamIds.isEmpty()) {
        requestNotificationDisable(state)
    }
    result.success(ok("streamId" to streamId, "stopped" to true))
}

