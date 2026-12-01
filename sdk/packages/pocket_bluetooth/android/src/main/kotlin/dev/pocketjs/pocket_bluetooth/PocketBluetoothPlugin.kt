package dev.pocketjs.pocket_bluetooth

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

internal fun resolveBleScanName(
    advertisedName: String?,
    previousName: String?,
    platformName: () -> String?,
): String = advertisedName?.takeIf { it.isNotEmpty() }
    ?: previousName?.takeIf { it.isNotEmpty() }
    ?: try {
        platformName().orEmpty()
    } catch (_: SecurityException) {
        ""
    }

/** Android Bluetooth LE transport for the independent Bluetooth group. */
@Suppress("DEPRECATION", "UNUSED_PARAMETER", "MemberVisibilityCanBePrivate")
class PocketBluetoothPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    companion object {
        internal const val CHANNEL_NAME = "com.pocketnexus.host/hardware/bluetooth"
        internal const val EVENTS_CHANNEL_NAME = "com.pocketnexus.host/hardware/bluetooth/events"
        internal const val MAX_QUEUED_EVENTS = 128
    }

    internal var applicationContext: Context? = null
    internal var channel: MethodChannel? = null
    internal var eventsChannel: EventChannel? = null
    internal val mainHandler = Handler(Looper.getMainLooper())

    internal val eventLock = Any()
    internal var eventSink: EventChannel.EventSink? = null
    internal val queuedEvents = ArrayDeque<Map<String, Any?>>()

    internal var bluetoothAdapter: BluetoothAdapter? = null
    internal var bluetoothScanner: BluetoothLeScanner? = null
    internal val bluetoothLock = Any()
    internal val discoveredDevices = ConcurrentHashMap<String, Map<String, Any?>>()
    internal val discoveredBluetoothDevices = ConcurrentHashMap<String, BluetoothDevice>()
    internal var pendingScanResult: MethodChannel.Result? = null
    internal var pendingScanOwnerSessionId: String? = null
    internal var pendingScanToken: String? = null
    internal enum class ScanCleanupResult { STOPPED, POWERED_OFF, UNCONFIRMED }

    internal data class ScanCleanup(
        val owner: String?,
        val token: String?,
        val adapterState: () -> Int?,
        val stop: () -> Unit,
        var ownerReleased: Boolean = false,
    ) {
        fun resolve(): ScanCleanupResult {
            val state = try { adapterState() } catch (_: Exception) { null }
            if (state == BluetoothAdapter.STATE_OFF) return ScanCleanupResult.POWERED_OFF
            if (state != BluetoothAdapter.STATE_ON) return ScanCleanupResult.UNCONFIRMED
            return try {
                stop()
                ScanCleanupResult.STOPPED
            } catch (_: Exception) {
                ScanCleanupResult.UNCONFIRMED
            }
        }
    }
    internal var scanCleanup: ScanCleanup? = null
    internal var pendingScanCallback: ScanCallback? = null
    internal var pendingScanGeneration: Long? = null
    internal var scanGeneration = 0L
    internal var scanTimeout: Runnable? = null
    internal val activeGattConnections = ConcurrentHashMap<String, PocketGattConnection>()
    internal val pendingGatts = ConcurrentHashMap<String, BluetoothGatt>()
    internal val pendingConnectionOwners = ConcurrentHashMap<String, String>()
    internal val pendingConnectionGenerations = ConcurrentHashMap<String, Long>()
    internal var connectionGeneration = 0L
    internal val pendingConnections = ConcurrentHashMap<String, MethodChannel.Result>()
    internal val connectionTimeouts = ConcurrentHashMap<String, Runnable>()
    internal val pendingDisconnects = ConcurrentHashMap<String, PendingBleDisconnect>()

    internal data class PendingBleDisconnect(
        val ownerSessionId: String,
        val connection: PocketGattConnection,
        val result: MethodChannel.Result,
        val timeout: Runnable,
    )

    internal data class NotificationKey(
        val deviceId: String,
        val serviceUuid: String,
        val characteristicUuid: String,
    )

    internal data class NotificationStream(
        val streamId: String,
        val sessionId: String,
        val key: NotificationKey,
        val connection: PocketGattConnection,
    )

    internal class NotificationState(
        val key: NotificationKey,
        val connection: PocketGattConnection,
        val enableValue: ByteArray,
    ) {
        val streamIds = LinkedHashMap<String, MethodChannel.Result?>()
        var configured = false
        var enableQueued = false
        var disableQueued = false
        var disableRequested = false
    }

    internal val notificationStreams = ConcurrentHashMap<String, NotificationStream>()
    internal val notificationStates = ConcurrentHashMap<NotificationKey, NotificationState>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
        eventsChannel = EventChannel(binding.binaryMessenger, EVENTS_CHANNEL_NAME).also { eventChannel ->
            eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val pending = synchronized(eventLock) {
                        eventSink = events
                        val values = queuedEvents.toList()
                        queuedEvents.clear()
                        values
                    }
                    pending.forEach(events::success)
                }

                override fun onCancel(arguments: Any?) {
                    synchronized(eventLock) { eventSink = null }
                }
            })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        disposeNativeResources("plugin detached")
        channel?.setMethodCallHandler(null)
        channel = null
        eventsChannel?.setStreamHandler(null)
        eventsChannel = null
        synchronized(eventLock) {
            eventSink = null
            queuedEvents.clear()
        }
        applicationContext = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments.asStringMap()
        when (call.method) {
            "startBleScan" -> startBleScan(
                (args["timeoutMs"] as? Number)?.toLong() ?: 1600L,
                normalizeSessionId(args["sessionId"]),
                normalizeScanToken(args["scanToken"]),
                (args["progressStreamId"] as? String)?.takeIf { it.length in 1..256 },
                scanProgressNames(args["progressDeviceNames"]),
                result,
            )
            "cancelBleScan" -> cancelBleScan(args, result)
            "finishBleScan" -> finishRequestedBleScan(args, result)
            "connectBleDevice" -> connectBleDevice(
                args["deviceId"] as? String,
                normalizeSessionId(args["sessionId"]),
                result,
            )
            "disconnectBleDevice" -> disconnectBleDevice(
                args["deviceId"] as? String,
                normalizeSessionId(args["sessionId"]),
                result,
            )
            "readBleCharacteristic" -> readBleCharacteristic(args, result)
            "writeBleCharacteristic" -> writeBleCharacteristic(args, result)
            "startHardwareStream" -> startHardwareStream(args, result)
            "stopHardwareStream" -> stopHardwareStream(args, result)
            "disposeSession" -> disposeSession(args, result)
            else -> result.success(error("hardware_unsupported", "unknown Bluetooth method: ${call.method}"))
        }
    }

    // Permission prompts/status are owned by the Dart permission provider.
    // These guards only fence an operation at the native API boundary.
    internal fun bluetoothPermissions(): List<String> = if (Build.VERSION.SDK_INT >= 31) {
        listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    } else if (Build.VERSION.SDK_INT >= 23) {
        listOf(Manifest.permission.ACCESS_FINE_LOCATION)
    } else {
        emptyList()
    }

    internal fun hasBluetoothPermissions(context: Context): Boolean =
        bluetoothPermissions().all { permission ->
            Build.VERSION.SDK_INT < 23 ||
                context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        }

    internal fun startHardwareStream(args: Map<String, Any?>, result: MethodChannel.Result) {
        val streamId = args["streamId"] as? String
        val sessionId = normalizeSessionId(args["sessionId"])
        val kind = args["kind"] as? String
        if (streamId.isNullOrBlank() || sessionId == null || kind != "ble.notifications") {
            result.success(error("invalid_argument", "ble.notifications requires streamId, sessionId and kind"))
            return
        }
        clearQueuedEvents(streamId)
        startBleNotificationStream(args, streamId, sessionId, result)
    }

    internal fun stopHardwareStream(args: Map<String, Any?>, result: MethodChannel.Result) {
        val streamId = args["streamId"] as? String
        val sessionId = normalizeSessionId(args["sessionId"])
        if (streamId.isNullOrBlank() || sessionId == null) {
            result.success(error("invalid_argument", "streamId and sessionId are required"))
            return
        }
        stopBleNotificationStream(streamId, sessionId, result)
    }

    // region Bluetooth LE

    internal fun startBleScan(
        timeoutMillis: Long,
        ownerSessionId: String?,
        scanToken: String?,
        progressStreamId: String?,
        progressDeviceNames: Set<String>,
        result: MethodChannel.Result,
    ) {
        val context = applicationContext
        if (context == null) {
            result.success(error("hardware_not_ready", "Android context is not attached"))
            return
        }
        val adapter = bluetoothAdapter(context)
        if (adapter == null) {
            result.success(error("hardware_unsupported", "Bluetooth LE is unavailable on this device"))
            return
        }
        if (!hasBluetoothPermissions(context)) {
            result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
            return
        }
        val adapterState = try {
            adapter.state
        } catch (_: SecurityException) {
            result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
            return
        }
        if (adapterState == BluetoothAdapter.STATE_OFF) {
            synchronized(bluetoothLock) {
                // This is physical-adapter state, not a successful assumption after an exception.
                resolveScanCleanup()
            }
        }
        if (adapterState != BluetoothAdapter.STATE_ON) {
            val code = if (adapterState == BluetoothAdapter.STATE_OFF) {
                "hardware_bluetooth_powered_off"
            } else {
                "hardware_bluetooth_unavailable"
            }
            result.success(error(code, "Bluetooth is not powered on"))
            return
        }
        val scanner = try {
            adapter.bluetoothLeScanner
        } catch (_: SecurityException) {
            result.success(error("hardware_permission_denied", "Bluetooth permission is not granted"))
            return
        }
        if (scanner == null) {
            result.success(error("hardware_bluetooth_unavailable", "Bluetooth LE scanner is unavailable"))
            return
        }
        val clampedTimeout = timeoutMillis.coerceIn(250L, 30_000L)
        val generation: Long
        val callback: ScanCallback
        val timeout: Runnable
        synchronized(bluetoothLock) {
            // An owner that already closed cannot send another cancel. Retry its
            // exact stored callback before deciding whether a new scan may start.
            if (scanCleanup?.ownerReleased == true) resolveScanCleanup()
            if (scanCleanup != null || pendingScanResult != null) {
                result.success(error("hardware_busy", "Bluetooth scan or cleanup is still pending"))
                return
            }
            generation = ++scanGeneration
            val reportedAddresses = HashSet<String>()
            callback = object : ScanCallback() {
                override fun onScanResult(callbackType: Int, result: ScanResult) {
                    if (!isActiveScan(generation)) return
                    val device = result.device ?: return
                    val id = try {
                        device.address
                    } catch (_: SecurityException) {
                        return
                    }
                    val scanRecord = result.scanRecord
                    val manufacturerData = LinkedHashMap<String, Any?>()
                    scanRecord?.manufacturerSpecificData?.let { entries ->
                        for (index in 0 until entries.size()) {
                            val companyId = entries.keyAt(index)
                            val bytes = entries.valueAt(index) ?: ByteArray(0)
                            manufacturerData[companyId.toString()] = bytes.map { it.toInt() and 0xff }
                        }
                    }
                    var discovered: Map<String, Any?>? = null
                    val reportProgress = synchronized(bluetoothLock) {
                        // Resolve and record the name together within this scan only.
                        if (pendingScanGeneration != generation || pendingScanResult == null) return
                        val name = resolveBleScanName(
                            scanRecord?.deviceName,
                            discoveredDevices[id]?.get("name") as? String,
                        ) { device.name }
                        val entry = mapOf(
                            "id" to id,
                            "name" to name,
                            "rssi" to result.rssi,
                            "manufacturerData" to manufacturerData,
                        )
                        discoveredBluetoothDevices[id] = device
                        discoveredDevices[id] = entry
                        discovered = entry
                        progressStreamId != null && name in progressDeviceNames && reportedAddresses.add(id)
                    }
                    val devicePayload = discovered
                    if (reportProgress && devicePayload != null) {
                        emitHardwareEvent(
                            mapOf("streamId" to progressStreamId, "data" to mapOf("device" to devicePayload)),
                            whileActive = { isActiveScan(generation) },
                        )
                    }
                }

                override fun onScanFailed(errorCode: Int) {
                    completeBleScan(
                        error("hardware_bluetooth_scan", "Bluetooth scan failed ($errorCode)"),
                        generation,
                    )
                }
            }
            timeout = Runnable { finishBleScan(generation) }
            discoveredDevices.clear()
            discoveredBluetoothDevices.clear()
            pendingScanResult = result
            pendingScanOwnerSessionId = ownerSessionId
            pendingScanToken = scanToken
            pendingScanCallback = callback
            pendingScanGeneration = generation
            scanTimeout = timeout
            bluetoothAdapter = adapter
            bluetoothScanner = scanner
        }
        mainHandler.postDelayed(timeout, clampedTimeout)
        try {
            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build()
            scanner.startScan(null, settings, callback)
        } catch (security: SecurityException) {
            completeBleScan(
                error("hardware_permission_denied", security.message ?: "Bluetooth scan permission is not granted"),
                generation,
            )
            return
        } catch (failure: Exception) {
            completeBleScan(
                error("hardware_bluetooth_scan", failure.message ?: "Bluetooth scan failed"),
                generation,
            )
            return
        }
    }

    internal fun cancelBleScan(args: Map<String, Any?>, result: MethodChannel.Result) {
        val owner = normalizeSessionId(args["sessionId"])
        val token = normalizeScanToken(args["scanToken"])
        if (owner == null || token == null) {
            result.success(error("invalid_argument", "sessionId and scanToken are required"))
            return
        }
        val cancelled = synchronized(bluetoothLock) {
            val debt = scanCleanup
            if (debt != null && debt.owner == owner && debt.token == token) {
                resolveScanCleanup()
            } else if (pendingScanOwnerSessionId == owner && pendingScanToken == token) {
                pendingScanGeneration?.let {
                    completeBleScan(error("hardware_bluetooth_scan_cancelled", "Bluetooth scan cancelled"), it)
                }
            } else {
                null
            }
        }
        if (cancelled == ScanCleanupResult.UNCONFIRMED) {
            result.success(error("hardware_bluetooth_scan_cancel_unconfirmed", "Bluetooth scan could not be stopped"))
        } else {
            result.success(ok("realBle" to true, "scanToken" to token, "cancelled" to (cancelled != null)))
        }
    }

    internal fun finishRequestedBleScan(args: Map<String, Any?>, result: MethodChannel.Result) {
        val owner = normalizeSessionId(args["sessionId"])
        val token = normalizeScanToken(args["scanToken"])
        if (owner == null || token == null) {
            result.success(error("invalid_argument", "sessionId and scanToken are required"))
            return
        }
        val outcome = synchronized(bluetoothLock) {
            if (pendingScanOwnerSessionId == owner && pendingScanToken == token) {
                pendingScanGeneration?.let(::finishBleScan)
            } else {
                null
            }
        }
        mainHandler.post {
            result.success(when (outcome) {
                ScanCleanupResult.UNCONFIRMED ->
                    error("hardware_bluetooth_scan_cancel_unconfirmed", "Bluetooth scan could not be stopped")
                ScanCleanupResult.POWERED_OFF ->
                    error("hardware_bluetooth_powered_off", "Bluetooth was powered off during the scan")
                else -> ok("realBle" to true, "scanToken" to token, "finished" to (outcome != null))
            })
        }
    }

    internal fun normalizeScanToken(value: Any?): String? =
        (value as? String)?.takeIf { it.matches(Regex("[A-Za-z0-9_-]{1,64}")) }

    internal fun scanProgressNames(value: Any?): Set<String> {
        val input = value as? List<*> ?: return emptySet()
        if (input.size !in 1..16 || input.any { it !is String || it.length !in 1..64 }) return emptySet()
        return input.filterIsInstance<String>().toSet()
    }

    internal fun isActiveScan(generation: Long): Boolean = synchronized(bluetoothLock) {
        pendingScanResult != null && pendingScanGeneration == generation
    }

    internal fun finishBleScan(generation: Long): ScanCleanupResult? = synchronized(bluetoothLock) {
        if (!isActiveScan(generation)) return null
        completeBleScan(
            ok(
                "realBle" to true,
                "state" to "poweredOn",
                "devices" to discoveredDevices.values.sortedBy { "${it["id"]}" },
            ),
            generation,
            normalCompletion = true,
        )
    }

    // Caller holds bluetoothLock. A failed stop leaves the same callback available for retry.
    internal fun resolveScanCleanup(): ScanCleanupResult {
        val debt = scanCleanup ?: return ScanCleanupResult.STOPPED
        val outcome = debt.resolve()
        if (outcome == ScanCleanupResult.UNCONFIRMED) return outcome
        scanCleanup = null
        return outcome
    }

    // null means the exact operation already finished. UNCONFIRMED leaves cleanup debt.
    internal fun completeBleScan(
        value: Map<String, Any?>,
        generation: Long? = null,
        normalCompletion: Boolean = false,
    ): ScanCleanupResult? {
        synchronized(bluetoothLock) {
            if (generation != null && pendingScanGeneration != generation) return null
            val callback = pendingScanResult ?: return null
            val adapter = bluetoothAdapter
            val activeScanner = bluetoothScanner
            val activeCallback = pendingScanCallback
            scanCleanup = ScanCleanup(
                owner = pendingScanOwnerSessionId,
                token = pendingScanToken,
                adapterState = { adapter?.state },
                stop = {
                    checkNotNull(activeScanner).stopScan(checkNotNull(activeCallback))
                },
            )
            scanTimeout?.let(mainHandler::removeCallbacks)
            pendingScanResult = null
            pendingScanOwnerSessionId = null
            pendingScanToken = null
            pendingScanCallback = null
            pendingScanGeneration = null
            scanTimeout = null
            bluetoothScanner = null
            val cleanup = resolveScanCleanup()
            val receipt = when {
                cleanup == ScanCleanupResult.UNCONFIRMED ->
                    error("hardware_bluetooth_scan_cancel_unconfirmed", "Bluetooth scan could not be stopped")
                normalCompletion && cleanup == ScanCleanupResult.POWERED_OFF ->
                    error("hardware_bluetooth_powered_off", "Bluetooth was powered off during the scan")
                else -> value
            }
            mainHandler.post { callback.success(receipt) }
            return cleanup
        }
    }

    internal fun completeBleScanForOwner(value: Map<String, Any?>, ownerSessionId: String?) {
        val generation = synchronized(bluetoothLock) {
            if (pendingScanResult == null || pendingScanOwnerSessionId != ownerSessionId) {
                return
            }
            pendingScanGeneration
        } ?: return
        completeBleScan(value, generation)
    }


    internal fun bluetoothAdapter(context: Context): BluetoothAdapter? {
        if (bluetoothAdapter != null) return bluetoothAdapter
        val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager ?: return null
        return try {
            manager.adapter.also { bluetoothAdapter = it }
        } catch (_: SecurityException) {
            null
        }
    }

    internal fun normalizeSessionId(value: Any?): String? =
        (value as? String)?.trim()?.takeIf { it.isNotEmpty() }

    internal fun ByteArray.unsignedBytes(): List<Int> = map { it.toInt() and 0xFF }

    internal fun emitHardwareEvent(event: Map<String, Any?>, whileActive: (() -> Boolean)? = null) {
        val sink = synchronized(eventLock) {
            val current = eventSink
            if (current == null && whileActive == null) {
                while (queuedEvents.size >= MAX_QUEUED_EVENTS) queuedEvents.removeFirst()
                queuedEvents.addLast(event)
            }
            current
        }
        if (sink != null) {
            mainHandler.post {
                val stillCurrent = synchronized(eventLock) { eventSink === sink }
                if (stillCurrent && whileActive?.invoke() != false) sink.success(event)
            }
        }
    }

    internal fun emitStreamDone(streamId: String) {
        clearQueuedEvents(streamId)
        emitHardwareEvent(mapOf("streamId" to streamId, "done" to true))
    }

    internal fun emitStreamErrorAndDone(streamId: String, code: String, message: String) {
        clearQueuedEvents(streamId)
        emitHardwareEvent(
            mapOf(
                "streamId" to streamId,
                "error" to mapOf("code" to code, "message" to message),
            ),
        )
        emitHardwareEvent(mapOf("streamId" to streamId, "done" to true))
    }

    internal fun clearQueuedEvents(streamId: String) {
        synchronized(eventLock) {
            val iterator = queuedEvents.iterator()
            while (iterator.hasNext()) {
                if (iterator.next()["streamId"] == streamId) iterator.remove()
            }
        }
    }

    internal fun ok(vararg values: Pair<String, Any?>): Map<String, Any?> {
        val result = LinkedHashMap<String, Any?>()
        result["ok"] = true
        values.forEach { result[it.first] = it.second }
        return result
    }

    internal fun disconnectReceipt(
        deviceId: String,
        disconnected: Boolean = false,
        closeConfirmed: Boolean = false,
        alreadyClosed: Boolean = false,
        pendingConnectCancelled: Boolean = false,
    ): Map<String, Any?> = ok(
        "realBle" to true,
        "deviceId" to deviceId,
        "disconnected" to disconnected,
        "closeConfirmed" to closeConfirmed,
        "alreadyClosed" to alreadyClosed,
        "pendingConnectCancelled" to pendingConnectCancelled,
    )

    internal fun error(code: String, message: String): Map<String, Any?> = linkedMapOf(
        "ok" to false,
        "errorCode" to code,
        "error" to message,
        "errorMessage" to message,
    )

    internal fun Any?.asStringMap(): Map<String, Any?> {
        val source = this as? Map<*, *> ?: return emptyMap()
        return source.entries.associate { (key, value) -> key.toString() to value }
    }

    // endregion
}

internal fun isNativeBleDisconnectConfirmation(newState: Int): Boolean =
    newState == BluetoothProfile.STATE_DISCONNECTED
