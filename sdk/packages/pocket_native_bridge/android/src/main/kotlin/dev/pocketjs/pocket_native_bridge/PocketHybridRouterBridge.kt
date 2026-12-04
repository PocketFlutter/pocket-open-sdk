package dev.pocketjs.pocket_native_bridge

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

typealias PocketAndroidNativeRouteFactory = (
    context: Context,
    uri: String,
    title: String?,
    params: Map<String, Any?>,
    onResult: (Map<String, Any?>) -> Unit,
) -> View

typealias PocketAndroidPocketContainerFactory = (
    context: Context,
    uri: String,
    title: String?,
    params: Map<String, Any?>,
) -> View

/**
 * Shared Android hybrid router coordinating `native://` dialogs/views,
 * `pocket://` container factories, and `OnBackPressedCallback` handling.
 */
object PocketHybridRouter {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val nativeRoutes = mutableMapOf<String, PocketAndroidNativeRouteFactory>()
    private var pocketContainerFactory: PocketAndroidPocketContainerFactory? = null
    private val presentedDialogs = mutableMapOf<String, Dialog>()
    private val completionHandlers = mutableMapOf<String, (Map<String, Any?>) -> Unit>()
    private val programmaticPops = mutableSetOf<String>()
    private var canPopInPocket: Boolean = false
    private var sequence: Int = 0
    internal var bridge: PocketHybridRouterBridge? = null

    fun registerNativeRoute(
        routeKey: String,
        factory: PocketAndroidNativeRouteFactory,
    ) {
        runOnMain { nativeRoutes[routeKey] = factory }
    }

    fun registerPocketContainerFactory(factory: PocketAndroidPocketContainerFactory) {
        runOnMain { pocketContainerFactory = factory }
    }

    fun open(
        uri: String,
        title: String? = null,
        params: Map<String, Any?> = emptyMap(),
        onResult: ((Map<String, Any?>) -> Unit)? = null,
    ) {
        runOnMain {
            sequence += 1
            val entryId = "native-$sequence"
            if (onResult != null) {
                completionHandlers[entryId] = onResult
            }
            presentRoute(entryId = entryId, uri = uri, title = title, params = params)
        }
    }

    fun setCanPop(canPop: Boolean, routeId: String? = null) {
        runOnMain {
            canPopInPocket = canPop
            bridge?.syncBackCallbackEnabled()
            @Suppress("UNUSED_VARIABLE")
            val ignored = routeId
        }
    }

    internal fun isCanPopInPocket(): Boolean = canPopInPocket

    internal fun hasPresentedDialogs(): Boolean = presentedDialogs.isNotEmpty()

    internal fun presentRoute(
        entryId: String,
        uri: String,
        title: String?,
        params: Map<String, Any?>,
    ): Boolean {
        val activity = bridge?.currentActivity() ?: return false
        if (activity.isFinishing || activity.isDestroyed) return false

        val dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_Light_NoActionBar_Fullscreen)
        val contentView: View = when {
            routeFactoryFor(uri) != null -> {
                routeFactoryFor(uri)!!.invoke(activity, uri, title, params) { payload ->
                    finishRoute(entryId = entryId, payload = payload, dismissDialog = true)
                }
            }

            uri.startsWith("pocket://") && pocketContainerFactory != null -> {
                pocketContainerFactory!!.invoke(activity, uri, title, params)
            }

            uri.startsWith("native://") -> {
                buildDefaultNativeView(
                    context = activity,
                    entryId = entryId,
                    uri = uri,
                    title = title,
                    params = params,
                    onPushPocket = { nextUri, nextTitle, nextParams ->
                        val containerFactory = pocketContainerFactory
                        if (containerFactory != null) {
                            val nestedId = "native-${++sequence}"
                            presentCustomViewDialog(
                                activity = activity,
                                entryId = nestedId,
                                view = containerFactory(activity, nextUri, nextTitle, nextParams),
                            )
                        } else {
                            bridge?.emit(
                                mapOf(
                                    "type" to "pushRequest",
                                    "uri" to nextUri,
                                    "title" to nextTitle,
                                    "params" to nextParams,
                                ),
                            )
                        }
                    },
                    onReturnResult = {
                        finishRoute(
                            entryId = entryId,
                            payload = mapOf(
                                "cancelled" to false,
                                "value" to mapOf("returnedFrom" to uri, "ok" to true),
                            ),
                            dismissDialog = true,
                        )
                    },
                    onClose = {
                        finishRoute(
                            entryId = entryId,
                            payload = mapOf("cancelled" to true, "reason" to "native_close"),
                            dismissDialog = true,
                        )
                    },
                )
            }

            else -> return false
        }

        dialog.setContentView(
            contentView,
            ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        dialog.setOnKeyListener { _, keyCode, event ->
            if (keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                if (canPopInPocket) {
                    bridge?.emit(mapOf("type" to "backRequested", "entryId" to entryId))
                    true
                } else {
                    finishRoute(
                        entryId = entryId,
                        payload = mapOf("cancelled" to true, "reason" to "native_back"),
                        dismissDialog = true,
                    )
                    true
                }
            } else {
                false
            }
        }
        dialog.setOnDismissListener {
            presentedDialogs.remove(entryId)
            bridge?.syncBackCallbackEnabled()
            if (!programmaticPops.remove(entryId)) {
                finishRoute(
                    entryId = entryId,
                    payload = mapOf("cancelled" to true, "reason" to "native_dismissed"),
                    dismissDialog = false,
                )
            }
        }
        presentedDialogs[entryId] = dialog
        bridge?.syncBackCallbackEnabled()
        dialog.show()
        return true
    }

    internal fun dismissRoute(entryId: String?): Boolean {
        val targetId = entryId ?: presentedDialogs.keys.lastOrNull() ?: return false
        val dialog = presentedDialogs.remove(targetId) ?: return false
        programmaticPops.add(targetId)
        completionHandlers.remove(targetId)
        if (dialog.isShowing) {
            dialog.dismiss()
        }
        bridge?.syncBackCallbackEnabled()
        return true
    }

    internal fun dismissTopForBack(): Boolean {
        val topId = presentedDialogs.keys.lastOrNull() ?: return false
        finishRoute(
            entryId = topId,
            payload = mapOf("cancelled" to true, "reason" to "native_back"),
            dismissDialog = true,
        )
        return true
    }

    private fun presentCustomViewDialog(activity: Activity, entryId: String, view: View) {
        val dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_Light_NoActionBar_Fullscreen)
        dialog.setContentView(view)
        dialog.setOnDismissListener {
            presentedDialogs.remove(entryId)
            bridge?.syncBackCallbackEnabled()
            if (!programmaticPops.remove(entryId)) {
                finishRoute(
                    entryId = entryId,
                    payload = mapOf("cancelled" to true, "reason" to "native_dismissed"),
                    dismissDialog = false,
                )
            }
        }
        presentedDialogs[entryId] = dialog
        bridge?.syncBackCallbackEnabled()
        dialog.show()
    }

    private fun finishRoute(
        entryId: String,
        payload: Map<String, Any?>,
        dismissDialog: Boolean,
    ) {
        runOnMain {
            if (dismissDialog) {
                val dialog = presentedDialogs.remove(entryId)
                if (dialog != null) {
                    programmaticPops.add(entryId)
                    if (dialog.isShowing) dialog.dismiss()
                }
            }
            bridge?.syncBackCallbackEnabled()
            completionHandlers.remove(entryId)?.invoke(payload)
            val event = HashMap<String, Any?>(payload)
            event["type"] = "popRequest"
            event["entryId"] = entryId
            bridge?.emit(event)
        }
    }

    private fun routeFactoryFor(uri: String): PocketAndroidNativeRouteFactory? {
        nativeRoutes[uri]?.let { return it }
        val host = android.net.Uri.parse(uri).host
        if (!host.isNullOrEmpty()) {
            nativeRoutes[host]?.let { return it }
        }
        return null
    }

    private fun buildDefaultNativeView(
        context: Context,
        entryId: String,
        uri: String,
        title: String?,
        params: Map<String, Any?>,
        onPushPocket: (String, String?, Map<String, Any?>) -> Unit,
        onReturnResult: () -> Unit,
        onClose: () -> Unit,
    ): View {
        val dp = context.resources.displayMetrics.density
        val pad = (20 * dp).toInt()
        val container = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
            setPadding(pad, pad * 2, pad, pad)
        }
        container.addView(TextView(context).apply {
            text = "NATIVE"
            textSize = 12f
            setTextColor(Color.DKGRAY)
        })
        container.addView(TextView(context).apply {
            text = title ?: uri
            textSize = 20f
            setTextColor(Color.BLACK)
        })
        container.addView(TextView(context).apply {
            text = uri
            textSize = 14f
            setTextColor(Color.GRAY)
        })
        container.addView(Button(context).apply {
            text = "Push Nested Pocket Page"
            setOnClickListener {
                val nestedUri = (params["nestedPocketUri"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "pocket://home"
                val nestedTitle = (params["nestedPocketTitle"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "Nested Pocket Page"
                onPushPocket(nestedUri, nestedTitle, mapOf("nested" to true, "from" to entryId))
            }
        })
        container.addView(Button(context).apply {
            text = "Return Result & Pop"
            setOnClickListener { onReturnResult() }
        })
        container.addView(Button(context).apply {
            text = "Close"
            setOnClickListener { onClose() }
        })
        return ScrollView(context).apply { addView(container) }
    }

    private fun runOnMain(work: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            work()
        } else {
            mainHandler.post(work)
        }
    }
}

internal class PocketHybridRouterBridge(
    private val mainHandler: Handler,
    private val activityProvider: () -> Activity?,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL_NAME = "dev.pocketjs.native_bridge/hybrid_router_methods"
        const val EVENT_CHANNEL_NAME = "dev.pocketjs.native_bridge/hybrid_router_events"
    }

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var backCallback: OnBackPressedCallback? = null

    fun attach(messenger: BinaryMessenger) {
        PocketHybridRouter.bridge = this
        methodChannel = MethodChannel(messenger, METHOD_CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL_NAME).also {
            it.setStreamHandler(this)
        }
    }

    fun detach() {
        detachFromActivity()
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        methodChannel = null
        eventChannel = null
        eventSink = null
        if (PocketHybridRouter.bridge === this) {
            PocketHybridRouter.bridge = null
        }
    }

    fun attachToActivity(activity: Activity) {
        detachFromActivity()
        if (activity is ComponentActivity) {
            val callback = object : OnBackPressedCallback(shouldInterceptBack()) {
                override fun handleOnBackPressed() {
                    if (PocketHybridRouter.isCanPopInPocket()) {
                        emit(mapOf("type" to "backRequested"))
                        return
                    }
                    if (PocketHybridRouter.dismissTopForBack()) {
                        return
                    }
                    isEnabled = false
                    activity.onBackPressedDispatcher.onBackPressed()
                    isEnabled = shouldInterceptBack()
                }
            }
            activity.onBackPressedDispatcher.addCallback(activity, callback)
            backCallback = callback
        }
    }

    fun detachFromActivity() {
        backCallback?.remove()
        backCallback = null
    }

    fun currentActivity(): Activity? = activityProvider()

    fun syncBackCallbackEnabled() {
        backCallback?.isEnabled = shouldInterceptBack()
    }

    fun emit(payload: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(payload)
        } else {
            mainHandler.post { eventSink?.success(payload) }
        }
        PocketNativeBridgeDirectBridge.emitEvent("router", payload)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    internal fun invokeDirect(method: String, args: Map<*, *>): Map<String, Any?> {
        val payload = dispatchSync(method, args)
            ?: return mapOf(
                "ok" to false,
                "error" to mapOf(
                    "code" to "unsupported_method",
                    "message" to "Unknown router method $method",
                ),
            )
        return mapOf("ok" to true, "result" to payload)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any?, Any?>()
        val payload = dispatchSync(call.method, args)
        if (payload != null) {
            result.success(payload)
        } else {
            result.notImplemented()
        }
    }

    private fun dispatchSync(method: String, args: Map<*, *>): Map<String, Any?>? {
        return when (method) {
            "push" -> {
                val entryId = (args["entryId"] as? String) ?: ""
                val uri = (args["uri"] as? String) ?: ""
                val title = args["title"] as? String
                val params = normalizeMap(args["params"] as? Map<*, *>)
                val presented = PocketHybridRouter.presentRoute(entryId, uri, title, params)
                mapOf(
                    "accepted" to true,
                    "presented" to presented,
                    "entryId" to entryId,
                    "uri" to uri,
                )
            }

            "pop" -> {
                val entryId = args["entryId"] as? String
                val popped = PocketHybridRouter.dismissRoute(entryId)
                mapOf("popped" to popped)
            }

            "replace" -> {
                val entryId = (args["entryId"] as? String) ?: ""
                val uri = (args["uri"] as? String) ?: ""
                val title = args["title"] as? String
                val params = normalizeMap(args["params"] as? Map<*, *>)
                PocketHybridRouter.dismissRoute(null)
                val presented = PocketHybridRouter.presentRoute(entryId, uri, title, params)
                mapOf(
                    "accepted" to true,
                    "presented" to presented,
                    "entryId" to entryId,
                    "uri" to uri,
                )
            }

            "setCanPop" -> {
                val canPop = (args["canPop"] as? Boolean) ?: false
                val routeId = args["routeId"] as? String
                PocketHybridRouter.setCanPop(canPop, routeId)
                mapOf(
                    "canPop" to canPop,
                    "nativeGestureEnabled" to !canPop,
                )
            }

            else -> null
        }
    }

    private fun shouldInterceptBack(): Boolean =
        PocketHybridRouter.isCanPopInPocket() || PocketHybridRouter.hasPresentedDialogs()

    private fun normalizeMap(raw: Map<*, *>?): Map<String, Any?> {
        if (raw == null) return emptyMap()
        val out = LinkedHashMap<String, Any?>(raw.size)
        for ((k, v) in raw) {
            if (k is String) out[k] = v
        }
        return out
    }
}
