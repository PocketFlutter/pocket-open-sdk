package dev.pocketjs.pocket_native_bridge

import android.os.Handler
import android.os.Looper
import androidx.annotation.Keep
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

@Keep
object PocketNativeBridgeDirectBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val nextCallId = AtomicInteger(0)

    @Volatile
    private var nativeLoaded: Boolean = false

    @Volatile
    private var activePlugin: PocketNativeBridgePlugin? = null

    @JvmStatic
    private external fun nativeEmitEventUtf8(domainUtf8: ByteArray, payloadUtf8: ByteArray)

    fun ensureNativeLoaded(): Boolean {
        if (nativeLoaded) return true
        return try {
            System.loadLibrary("pocket_native_bridge_direct")
            nativeLoaded = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    internal fun attach(plugin: PocketNativeBridgePlugin) {
        ensureNativeLoaded()
        activePlugin = plugin
    }

    internal fun detach(plugin: PocketNativeBridgePlugin) {
        if (activePlugin === plugin) {
            activePlugin = null
        }
    }

    internal fun emitEvent(domain: String, payload: Map<String, Any?>) {
        if (!nativeLoaded) return
        val json = toJsonObject(payload).toString()
        nativeEmitEventUtf8(
            domain.toByteArray(Charsets.UTF_8),
            json.toByteArray(Charsets.UTF_8),
        )
    }

    @Keep
    @JvmStatic
    fun onDirectEventListenerAttached() {
        val plugin = activePlugin ?: return
        runOnMainAsyncOrInline {
            plugin.replayDirectInitialState()
        }
    }

    @Keep
    @JvmStatic
    fun invokeDirectUtf8(
        domainUtf8: ByteArray,
        methodUtf8: ByteArray,
        payloadUtf8: ByteArray,
    ): ByteArray {
        val response = invokeDirect(
            String(domainUtf8, Charsets.UTF_8),
            String(methodUtf8, Charsets.UTF_8),
            String(payloadUtf8, Charsets.UTF_8),
        )
        return response.toByteArray(Charsets.UTF_8)
    }

    @Keep
    @JvmStatic
    fun invokeDirect(domain: String, method: String, payloadJson: String): String {
        val plugin = activePlugin
            ?: return encodeEnvelope(
                mapOf(
                    "ok" to false,
                    "error" to mapOf(
                        "code" to "plugin_unavailable",
                        "message" to "PocketNativeBridgePlugin is not attached",
                    ),
                ),
            )
        val args = parseArgs(payloadJson)
        val envelope = when (domain) {
            "system" -> invokeSystemDomain(plugin, method, args)
            "display" -> runOnMainSync { plugin.invokeDisplayDirect(method, args) }
            "router" -> runOnMainSync { plugin.invokeRouterDirect(method, args) }
            else -> mapOf(
                "ok" to false,
                "error" to mapOf(
                    "code" to "unsupported_domain",
                    "message" to "Unknown direct bridge domain $domain",
                ),
            )
        }
        return encodeEnvelope(envelope)
    }

    private fun invokeSystemDomain(
        plugin: PocketNativeBridgePlugin,
        method: String,
        args: Map<String, Any?>,
    ): Map<String, Any?> {
        return when (method) {
            "deviceInfo", "openUrl", "share" -> runOnMainSync {
                val outRef = AtomicReference<Map<String, Any?>>()
                val handled = plugin.invokeSystemDirect(method, args) { result ->
                    outRef.set(result)
                }
                if (!handled) {
                    mapOf(
                        "ok" to false,
                        "error" to mapOf(
                            "code" to "unsupported_method",
                            "message" to "Unknown system method $method",
                        ),
                    )
                } else {
                    mapOf("ok" to true, "result" to (outRef.get() ?: emptyMap<String, Any?>()))
                }
            }

            "alert" -> {
                val callId = "android-direct-${nextCallId.incrementAndGet()}"
                runOnMainAsyncOrInline {
                    plugin.invokeSystemDirect(method, args) { result ->
                        emitEvent(
                            "response",
                            mapOf(
                                "callId" to callId,
                                "ok" to true,
                                "result" to result,
                            ),
                        )
                    }
                }
                mapOf("ok" to true, "pending" to true, "callId" to callId)
            }

            else -> mapOf(
                "ok" to false,
                "error" to mapOf(
                    "code" to "unsupported_method",
                    "message" to "Unknown system method $method",
                ),
            )
        }
    }

    private fun runOnMainAsyncOrInline(work: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            work()
        } else {
            mainHandler.post(work)
        }
    }

    private fun <T> runOnMainSync(work: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return work()
        }
        val ref = AtomicReference<T>()
        val errorRef = AtomicReference<Throwable>()
        val latch = CountDownLatch(1)
        mainHandler.post {
            try {
                ref.set(work())
            } catch (t: Throwable) {
                errorRef.set(t)
            } finally {
                latch.countDown()
            }
        }
        if (!latch.await(10, TimeUnit.SECONDS)) {
            throw IllegalStateException("Timed out waiting for Android main thread execution")
        }
        errorRef.get()?.let { throw it }
        return ref.get()
    }

    private fun parseArgs(payloadJson: String): Map<String, Any?> {
        if (payloadJson.isBlank()) return emptyMap()
        return try {
            val obj = JSONObject(payloadJson)
            fromJsonObject(obj)
        } catch (_: Throwable) {
            emptyMap()
        }
    }

    private fun fromJsonObject(obj: JSONObject): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>(obj.length())
        val keys = obj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            out[key] = fromJsonValue(obj.opt(key))
        }
        return out
    }

    private fun fromJsonArray(array: JSONArray): List<Any?> {
        val out = ArrayList<Any?>(array.length())
        for (i in 0 until array.length()) {
            out.add(fromJsonValue(array.opt(i)))
        }
        return out
    }

    private fun fromJsonValue(value: Any?): Any? {
        return when (value) {
            null, JSONObject.NULL -> null
            is JSONObject -> fromJsonObject(value)
            is JSONArray -> fromJsonArray(value)
            else -> value
        }
    }

    private fun encodeEnvelope(payload: Map<String, Any?>): String {
        return toJsonObject(payload).toString()
    }

    private fun toJsonObject(map: Map<*, *>): JSONObject {
        val obj = JSONObject()
        for ((k, v) in map) {
            if (k is String) {
                obj.put(k, toJsonValue(v))
            }
        }
        return obj
    }

    private fun toJsonValue(value: Any?): Any {
        return when (value) {
            null -> JSONObject.NULL
            is JSONObject, is JSONArray, is Boolean, is Number, is String -> value
            is Map<*, *> -> toJsonObject(value)
            is Iterable<*> -> JSONArray().apply { value.forEach { put(toJsonValue(it)) } }
            is Array<*> -> JSONArray().apply { value.forEach { put(toJsonValue(it)) } }
            else -> value.toString()
        }
    }
}
