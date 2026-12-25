package dev.pocketjs.pocket_bluetooth

import dev.pocketjs.pocket_bluetooth.PocketBluetoothPlugin.PendingBleDisconnect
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


internal fun PocketBluetoothPlugin.connectBleDevice(
    deviceId: String?,
    ownerSessionId: String?,
    result: MethodChannel.Result,
) {
    if (deviceId.isNullOrBlank()) {
        result.success(error("invalid_argument", "deviceId must not be empty"))
        return
    }
    val context = applicationContext
    val adapter = context?.let(::bluetoothAdapter)
    if (context == null || adapter == null) {
        result.success(error("hardware_unsupported", "Bluetooth LE is unavailable on this device"))
        return
    }
    if (!hasBluetoothPermissions(context)) {
        result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
        return
    }
    val adapterEnabled = try {
        adapter.isEnabled
    } catch (_: SecurityException) {
        result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
        return
    }
    if (!adapterEnabled) {
        result.success(error("hardware_bluetooth_unavailable", "Bluetooth is not powered on"))
        return
    }
    val device = discoveredBluetoothDevices[deviceId]
    if (device == null) {
        result.success(error("hardware_not_found", "device was not discovered by this host"))
        return
    }
    if (pendingDisconnects.containsKey(deviceId)) {
        result.success(error("hardware_busy", "Bluetooth disconnect is still pending"))
        return
    }
    activeGattConnections[deviceId]?.let { connection ->
        if (connection.isClosed()) {
            activeGattConnections.remove(deviceId, connection)
            handleGattDisconnected(
                deviceId,
                "hardware_bluetooth_disconnected",
                "Bluetooth connection was lost",
            )
        }
    }
    val current = activeGattConnections[deviceId]
    if (current != null) {
        if (current.ownerSessionId != ownerSessionId) {
            result.success(error("hardware_owner_mismatch", "Bluetooth device is owned by another session"))
        } else {
            val inventory = current.serviceInventory()
            val maxWrite = current.maxWriteLength()
            result.success(
                ok(
                    "realBle" to true,
                    "device" to deviceId,
                    "state" to "connected",
                    "mtu" to current.negotiatedMtu,
                    "maxWriteLength" to maxWrite,
                    "maxWriteWithResponseLength" to maxWrite,
                    "maxWriteWithoutResponseLength" to maxWrite,
                    "services" to inventory,
                    "serviceUuids" to inventory.mapNotNull { it["uuid"] as? String },
                ),
            )
        }
        return
    }
    val generation: Long
    synchronized(bluetoothLock) {
        if (pendingConnections.containsKey(deviceId)) {
            result.success(error("hardware_busy", "connection is already pending"))
            return
        }
        generation = ++connectionGeneration
        pendingConnections[deviceId] = result
        pendingConnectionOwners[deviceId] = ownerSessionId ?: ""
        pendingConnectionGenerations[deviceId] = generation
    }
    val callback = object : BluetoothGattCallback() {
        private val connectFinished = java.util.concurrent.atomic.AtomicBoolean(false)
        @Volatile
        private var mtuTimeoutRunnable: Runnable? = null

        private fun completeConnectResult(connection: PocketGattConnection) {
            if (!connectFinished.compareAndSet(false, true)) return
            mtuTimeoutRunnable?.let(mainHandler::removeCallbacks)
            mtuTimeoutRunnable = null
            val inventory = connection.serviceInventory()
            val maxWrite = connection.maxWriteLength()
            finishConnection(
                deviceId,
                ok(
                    "realBle" to true,
                    "device" to deviceId,
                    "state" to "connected",
                    "mtu" to connection.negotiatedMtu,
                    "maxWriteLength" to maxWrite,
                    "maxWriteWithResponseLength" to maxWrite,
                    "maxWriteWithoutResponseLength" to maxWrite,
                    "services" to inventory,
                    "serviceUuids" to inventory.mapNotNull { it["uuid"] as? String },
                ),
                generation,
            )
        }

        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            val activeConnection = activeGattConnections[deviceId]
            val connection = activeConnection?.takeIf { it.ownsGatt(gatt) }
                ?: pendingDisconnects[deviceId]?.connection?.takeIf { it.ownsGatt(gatt) }
            if (connection != null) {
                if (status != BluetoothGatt.GATT_SUCCESS || newState == BluetoothProfile.STATE_DISCONNECTED) {
                    val message = "Bluetooth connection was lost ($status)"
                    connection.disconnect(
                        "hardware_bluetooth_disconnected",
                        message,
                    )
                    handleGattDisconnected(
                        deviceId,
                        "hardware_bluetooth_disconnected",
                        message,
                        expectedGatt = gatt,
                    )
                    if (isPendingConnection(deviceId, generation)) {
                        mtuTimeoutRunnable?.let(mainHandler::removeCallbacks)
                        mtuTimeoutRunnable = null
                        finishConnection(
                            deviceId,
                            error("hardware_bluetooth_disconnected", message),
                            generation,
                        )
                    }
                    if (isNativeBleDisconnectConfirmation(newState)) {
                        confirmGattDisconnect(deviceId, connection, gatt)
                    }
                }
                return
            }
            if (activeConnection != null) {
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            if (!isPendingConnection(deviceId, generation)) {
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            val pendingGatt = pendingGatts[deviceId]
            if (pendingGatt != null && pendingGatt !== gatt) {
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            if (status != BluetoothGatt.GATT_SUCCESS) {
                finishConnection(deviceId, error("hardware_bluetooth_connect", "Bluetooth connection failed ($status)"), generation)
                try { gatt.close() } catch (_: Exception) { }
            } else if (newState == BluetoothProfile.STATE_CONNECTED) {
                try {
                    if (!gatt.discoverServices()) {
                        finishConnection(deviceId, error("hardware_bluetooth_services", "service discovery could not be started"), generation)
                        try { gatt.close() } catch (_: Exception) { }
                    }
                } catch (security: SecurityException) {
                    finishConnection(deviceId, error("hardware_bluetooth_services", security.message ?: "service discovery failed"), generation)
                    try { gatt.close() } catch (_: Exception) { }
                }
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                finishConnection(deviceId, error("hardware_bluetooth_connect", "Bluetooth connection failed ($status)"), generation)
                try { gatt.close() } catch (_: Exception) { }
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val active = activeGattConnections[deviceId]
            if (active != null) {
                if (!active.ownsGatt(gatt)) {
                    try { gatt.close() } catch (_: Exception) { }
                }
                return
            }
            val pendingSnapshot = pendingConnectionSnapshot(deviceId, generation, gatt)
            if (pendingSnapshot == null) {
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            if (status != BluetoothGatt.GATT_SUCCESS) {
                finishConnection(deviceId, error("hardware_bluetooth_services", "service discovery failed ($status)"), generation)
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            val services = try {
                gatt.services.orEmpty()
            } catch (_: SecurityException) {
                null
            }
            if (services == null) {
                finishConnection(
                    deviceId,
                    error("hardware_bluetooth_services", "Bluetooth services could not be read"),
                    generation,
                )
                try { gatt.close() } catch (_: Exception) { }
                return
            }
            val connection = PocketGattConnection(
                deviceId = deviceId,
                ownerSessionId = pendingSnapshot.ownerSessionId,
                gatt = gatt,
                mainHandler = mainHandler,
                onNotification = { serviceUuid, characteristicUuid, value ->
                    handleBleNotification(deviceId, serviceUuid, characteristicUuid, value)
                },
                onDisconnected = { disconnectedDeviceId, code, message ->
                    handleGattDisconnected(disconnectedDeviceId, code, message, gatt)
                },
            )
            if (!activatePendingConnection(deviceId, generation, gatt, connection)) {
                connection.close()
                return
            }
            val mtuRequested = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                try {
                    gatt.requestMtu(512)
                } catch (_: SecurityException) {
                    false
                } catch (_: Exception) {
                    false
                }
            } else {
                false
            }
            if (!mtuRequested) {
                completeConnectResult(connection)
                return
            }
            val fallback = Runnable { completeConnectResult(connection) }
            mtuTimeoutRunnable = fallback
            mainHandler.postDelayed(fallback, 2_000L)
        }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            val connection = activeGattConnections[deviceId]?.takeIf { it.ownsGatt(gatt) } ?: return
            if (status == BluetoothGatt.GATT_SUCCESS && mtu >= 23) {
                connection.negotiatedMtu = mtu
            }
            completeConnectResult(connection)
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: android.bluetooth.BluetoothGattCharacteristic,
            status: Int,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onCharacteristicRead(characteristic, status)
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: android.bluetooth.BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onCharacteristicRead(characteristic, value, status)
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: android.bluetooth.BluetoothGattCharacteristic,
            status: Int,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onCharacteristicWrite(characteristic, status)
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onDescriptorWrite(descriptor, status)
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: android.bluetooth.BluetoothGattCharacteristic,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onCharacteristicChanged(
                characteristic,
                characteristic.value?.copyOf() ?: ByteArray(0),
                )
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: android.bluetooth.BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            activeGattConnections[deviceId]
                ?.takeIf { it.ownsGatt(gatt) }
                ?.onCharacteristicChanged(characteristic, value)
        }
    }
    try {
        val gatt = if (Build.VERSION.SDK_INT >= 23) {
            device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)
        } else {
            device.connectGatt(context, false, callback)
        }
        if (gatt == null) {
            if (clearPendingConnection(deviceId, generation)) {
                result.success(error("hardware_bluetooth_connect", "Bluetooth connection could not be started"))
            }
            return
        }
        if (!registerPendingGatt(deviceId, generation, gatt)) return
    } catch (security: SecurityException) {
        if (clearPendingConnection(deviceId, generation)) {
            result.success(error("hardware_permission_denied", security.message ?: "Bluetooth connection permission is not granted"))
        }
        return
    } catch (failure: Exception) {
        if (clearPendingConnection(deviceId, generation)) {
            result.success(error("hardware_bluetooth_connect", failure.message ?: "Bluetooth connection could not be started"))
        }
        return
    }
    val timeout = Runnable {
        finishConnection(deviceId, error("hardware_timeout", "Bluetooth connection timed out"), generation)
    }
    if (installConnectionTimeout(deviceId, generation, timeout)) {
        mainHandler.postDelayed(timeout, 15_000L)
    }
}

internal fun PocketBluetoothPlugin.disconnectBleDevice(
    deviceId: String?,
    ownerSessionId: String?,
    result: MethodChannel.Result,
) {
    if (deviceId.isNullOrBlank() || ownerSessionId.isNullOrBlank()) {
        result.success(error("invalid_argument", "deviceId and sessionId are required"))
        return
    }

    val snapshot = synchronized(bluetoothLock) {
        val connection = activeGattConnections[deviceId]
        val pendingCallback = pendingConnections[deviceId]
        val pendingOwner = pendingConnectionOwners[deviceId]?.takeIf { it.isNotEmpty() }
        val generation = pendingConnectionGenerations[deviceId]
        val ownerMismatch = (connection != null && connection.ownerSessionId != ownerSessionId) ||
            (pendingCallback != null && pendingOwner != ownerSessionId)
        val cancellation = if (!ownerMismatch && pendingCallback != null && generation != null &&
            pendingConnectionGenerations[deviceId] == generation &&
            pendingConnections.remove(deviceId, pendingCallback)) {
            PendingConnectCancellation(
                callback = pendingCallback,
                gatt = pendingGatts.remove(deviceId),
                timeout = connectionTimeouts.remove(deviceId),
            ).also {
                pendingConnectionOwners.remove(deviceId)
                pendingConnectionGenerations.remove(deviceId)
            }
        } else {
            null
        }
        DisconnectSnapshot(connection, ownerMismatch, cancellation)
    }
    if (snapshot.ownerMismatch) {
        result.success(error("hardware_owner_mismatch", "Bluetooth connection attempt is owned by another session"))
        return
    }
    pendingDisconnects[deviceId]?.let { pending ->
        val response = if (pending.ownerSessionId == ownerSessionId) {
            error("hardware_busy", "Bluetooth disconnect is already pending")
        } else {
            error("hardware_owner_mismatch", "Bluetooth device is owned by another session")
        }
        result.success(response)
        return
    }

    snapshot.pendingConnectCancellation?.let { cancellation ->
        cancellation.timeout?.let(mainHandler::removeCallbacks)
        mainHandler.post {
            cancellation.callback.success(
                error("hardware_cancelled", "Bluetooth connection was cancelled by disconnect"),
            )
        }
        if (cancellation.gatt?.let { snapshot.connection?.ownsGatt(it) == true } != true) {
            try { cancellation.gatt?.close() } catch (_: Exception) { }
        }
    }

    val connection = snapshot.connection
    if (connection == null) {
        if (snapshot.pendingConnectCancellation != null) {
            result.success(
                disconnectReceipt(deviceId, pendingConnectCancelled = true),
            )
        } else {
            result.success(disconnectReceipt(deviceId, alreadyClosed = true))
        }
        return
    }

    if (connection.isClosed()) {
        handleGattDisconnected(
            deviceId,
            "hardware_bluetooth_disconnected",
            "Bluetooth connection was released",
            expectedConnection = connection,
        )
        result.success(disconnectReceipt(deviceId, alreadyClosed = true))
        return
    }

    val context = applicationContext
    if (context == null || bluetoothAdapter(context) == null) {
        result.success(error("hardware_unsupported", "Bluetooth LE is unavailable on this device"))
        return
    }
    if (!hasBluetoothPermissions(context)) {
        result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
        return
    }

    lateinit var pendingDisconnect: PendingBleDisconnect
    val timeout = Runnable {
        if (pendingDisconnects.remove(deviceId, pendingDisconnect)) {
            connection.close()
            mainHandler.post {
                result.success(error("hardware_timeout", "Bluetooth disconnect was not confirmed"))
            }
        }
    }
    pendingDisconnect = PendingBleDisconnect(ownerSessionId, connection, result, timeout)
    if (pendingDisconnects.putIfAbsent(deviceId, pendingDisconnect) != null) {
        result.success(error("hardware_busy", "Bluetooth disconnect is already pending"))
        return
    }
    mainHandler.postDelayed(timeout, 12_000L)
    if (!connection.requestDisconnect() && pendingDisconnects.remove(deviceId, pendingDisconnect)) {
        mainHandler.removeCallbacks(timeout)
        connection.close()
        result.success(error("hardware_bluetooth_disconnect", "Bluetooth disconnect could not be started"))
    }
}

internal fun PocketBluetoothPlugin.isPendingConnection(deviceId: String, generation: Long): Boolean = synchronized(bluetoothLock) {
    pendingConnections.containsKey(deviceId) && pendingConnectionGenerations[deviceId] == generation
}

internal fun PocketBluetoothPlugin.pendingConnectionSnapshot(
    deviceId: String,
    generation: Long,
    gatt: BluetoothGatt,
): PendingConnectionSnapshot? = synchronized(bluetoothLock) {
    if (pendingConnections[deviceId] == null || pendingConnectionGenerations[deviceId] != generation) {
        return null
    }
    val pendingGatt = pendingGatts[deviceId]
    if (pendingGatt != null && pendingGatt !== gatt) return null
    PendingConnectionSnapshot(pendingConnectionOwners[deviceId]?.takeIf { it.isNotEmpty() })
}

internal fun PocketBluetoothPlugin.activatePendingConnection(
    deviceId: String,
    generation: Long,
    gatt: BluetoothGatt,
    connection: PocketGattConnection,
): Boolean = synchronized(bluetoothLock) {
    if (pendingConnections[deviceId] == null || pendingConnectionGenerations[deviceId] != generation) {
        return false
    }
    val pendingGatt = pendingGatts[deviceId]
    if (pendingGatt != null && pendingGatt !== gatt) return false
    pendingGatts.remove(deviceId, gatt)
    activeGattConnections[deviceId] = connection
    true
}

internal fun PocketBluetoothPlugin.clearPendingConnection(deviceId: String, generation: Long): Boolean {
    val timeout = synchronized(bluetoothLock) {
        if (pendingConnectionGenerations[deviceId] != generation) return false
        pendingConnections.remove(deviceId)
        pendingConnectionOwners.remove(deviceId)
        pendingConnectionGenerations.remove(deviceId)
        connectionTimeouts.remove(deviceId)
    }
    timeout?.let(mainHandler::removeCallbacks)
    return true
}

internal fun PocketBluetoothPlugin.installConnectionTimeout(
    deviceId: String,
    generation: Long,
    timeout: Runnable,
): Boolean = synchronized(bluetoothLock) {
    if (!isPendingConnection(deviceId, generation)) return false
    connectionTimeouts[deviceId] = timeout
    true
}

internal fun PocketBluetoothPlugin.registerPendingGatt(deviceId: String, generation: Long, gatt: BluetoothGatt): Boolean {
    if (activeGattConnections[deviceId]?.ownsGatt(gatt) == true) return true
    val accepted = synchronized(bluetoothLock) {
        if (!isPendingConnection(deviceId, generation)) {
            false
        } else {
            pendingGatts[deviceId] = gatt
            true
        }
    }
    if (accepted) return true
    try { gatt.close() } catch (_: Exception) { }
    return false
}

internal fun PocketBluetoothPlugin.finishConnection(
    deviceId: String,
    value: Map<String, Any?>,
    generation: Long? = null,
): Boolean {
    var callback: MethodChannel.Result? = null
    var pendingGatt: BluetoothGatt? = null
    var timeout: Runnable? = null
    synchronized(bluetoothLock) {
        if (generation != null && pendingConnectionGenerations[deviceId] != generation) return false
        callback = pendingConnections.remove(deviceId)
        if (callback == null) return false
        pendingGatt = pendingGatts.remove(deviceId)
        pendingConnectionOwners.remove(deviceId)
        pendingConnectionGenerations.remove(deviceId)
        timeout = connectionTimeouts.remove(deviceId)
    }
    timeout?.let(mainHandler::removeCallbacks)
    if (value["ok"] != true) {
        try {
            pendingGatt?.close()
        } catch (_: Exception) {
            // The adapter may already have closed the GATT instance.
        }
    }
    val callbackValue = callback ?: return false
    mainHandler.post { callbackValue.success(value) }
    return true
}

internal data class BleIdentity(
    val sessionId: String,
    val deviceId: String,
    val serviceUuid: String,
    val characteristicUuid: String,
)

internal data class PendingConnectionSnapshot(val ownerSessionId: String?)

internal data class PendingConnectCancellation(
    val callback: MethodChannel.Result,
    val gatt: BluetoothGatt?,
    val timeout: Runnable?,
)

internal data class DisconnectSnapshot(
    val connection: PocketGattConnection?,
    val ownerMismatch: Boolean,
    val pendingConnectCancellation: PendingConnectCancellation?,
)


internal fun PocketBluetoothPlugin.handleGattDisconnected(
    deviceId: String,
    code: String = "hardware_bluetooth_disconnected",
    message: String,
    expectedGatt: BluetoothGatt? = null,
    expectedConnection: PocketGattConnection? = null,
) {
    val active = activeGattConnections[deviceId]
    val matchesActive = when {
        expectedConnection != null -> active === expectedConnection
        expectedGatt != null -> active?.ownsGatt(expectedGatt) == true
        else -> true
    }
    if (matchesActive) {
        if (active != null) {
            activeGattConnections.remove(deviceId, active)
        } else {
            activeGattConnections.remove(deviceId)
        }
    }
    val states = notificationStates.values.filter { state ->
        state.key.deviceId == deviceId &&
            when {
                expectedConnection != null -> state.connection === expectedConnection
                expectedGatt != null -> state.connection.ownsGatt(expectedGatt)
                else -> true
            }
    }.toList()
    states.forEach { state ->
        failNotificationState(state, code, message)
    }
    notificationStreams.values
        .filter { stream ->
            stream.key.deviceId == deviceId &&
                when {
                    expectedConnection != null -> stream.connection === expectedConnection
                    expectedGatt != null -> stream.connection.ownsGatt(expectedGatt)
                    else -> true
                }
        }
        .toList()
        .forEach { stream ->
            if (notificationStreams.remove(stream.streamId, stream)) {
                emitStreamErrorAndDone(stream.streamId, code, message)
            }
        }
}

/** Only the Android GATT state callback can confirm the native link closed. */
internal fun PocketBluetoothPlugin.confirmGattDisconnect(
    deviceId: String,
    connection: PocketGattConnection,
    gatt: BluetoothGatt,
) {
    val disconnect = pendingDisconnects[deviceId] ?: return
    if (disconnect.connection !== connection ||
        disconnect.ownerSessionId != connection.ownerSessionId ||
        !connection.ownsGatt(gatt) ||
        !pendingDisconnects.remove(deviceId, disconnect)) {
        return
    }
    mainHandler.removeCallbacks(disconnect.timeout)
    mainHandler.post {
        disconnect.result.success(
            disconnectReceipt(deviceId, disconnected = true, closeConfirmed = true),
        )
    }
}

// endregion

internal fun PocketBluetoothPlugin.disposeSession(args: Map<String, Any?>, result: MethodChannel.Result) {
    val ownerSessionId = normalizeSessionId(args["sessionId"])
    cancelBluetoothOperations(
        "hardware session disposed",
        ownerSessionId = ownerSessionId,
        includeAll = false,
    )
    if (ownerSessionId == null) {
        result.success(ok("disposed" to true))
    } else {
        result.success(ok("disposed" to true, "sessionId" to ownerSessionId))
    }
}

internal fun PocketBluetoothPlugin.disposeNativeResources(reason: String) {
    cancelBluetoothOperations(reason, ownerSessionId = null, includeAll = true)
}

internal fun PocketBluetoothPlugin.cancelBluetoothOperations(
    reason: String,
    ownerSessionId: String?,
    includeAll: Boolean,
) {
    pendingDisconnects.entries.toList().forEach { (deviceId, disconnect) ->
        if (includeAll || disconnect.ownerSessionId == ownerSessionId) {
            if (pendingDisconnects.remove(deviceId, disconnect)) {
                mainHandler.removeCallbacks(disconnect.timeout)
                mainHandler.post {
                    disconnect.result.success(error("plugin_revoked", reason))
                }
            }
        }
    }
    synchronized(bluetoothLock) {
        val priorDebt = scanCleanup
        if (priorDebt != null && (includeAll || priorDebt.owner == ownerSessionId)) {
            priorDebt.ownerReleased = true
            resolveScanCleanup()
        }
        if (includeAll) {
            completeBleScan(error("plugin_revoked", reason))
        } else {
            completeBleScanForOwner(error("plugin_revoked", reason), ownerSessionId)
        }
        val debt = scanCleanup
        if (debt != null && (includeAll || debt.owner == ownerSessionId)) debt.ownerReleased = true
    }
    val pending = synchronized(bluetoothLock) {
        pendingConnections.keys.toList().map { deviceId ->
            Triple(
                deviceId,
                pendingConnectionOwners[deviceId]?.takeIf { it.isNotEmpty() },
                pendingConnectionGenerations[deviceId],
            )
        }
    }
    pending.forEach { (deviceId, owner, generation) ->
        if (generation != null && (includeAll || owner == ownerSessionId)) {
            val completed = finishConnection(
                deviceId,
                error("plugin_revoked", reason),
                generation,
            )
            if (completed) {
                try { pendingGatts.remove(deviceId)?.close() } catch (_: Exception) { }
            }
        }
    }
    activeGattConnections.entries.toList().forEach { (deviceId, connection) ->
        if (includeAll || connection.ownerSessionId == ownerSessionId) {
            connection.close()
            activeGattConnections.remove(deviceId, connection)
        }
    }
    notificationStreams.values.toList().forEach { stream ->
        if (includeAll || stream.sessionId == ownerSessionId) {
            notificationStreams.remove(stream.streamId, stream)
            val state = notificationStates[stream.key]
            val pendingStart = state?.streamIds?.remove(stream.streamId)
            pendingStart?.success(error("plugin_revoked", reason))
            emitStreamErrorAndDone(stream.streamId, "plugin_revoked", reason)
            if (state != null && state.streamIds.isEmpty()) {
                requestNotificationDisable(state)
            }
        }
    }
    if (includeAll) {
        pendingGatts.values.toList().forEach { gatt ->
            try { gatt.close() } catch (_: Exception) { }
        }
        pendingGatts.clear()
        pendingConnectionOwners.clear()
        pendingConnectionGenerations.clear()
        notificationStates.clear()
        notificationStreams.clear()
    }
}

