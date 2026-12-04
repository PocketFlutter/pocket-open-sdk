package dev.pocketjs.pocket_native_bridge

import android.app.Activity
import android.app.Application
import android.app.Presentation
import android.content.Context
import android.hardware.display.DisplayManager
import android.media.MediaRouter
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Display
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result

class PocketNativeBridgePlugin :
    FlutterPlugin,
    ActivityAware,
    MethodCallHandler,
    EventChannel.StreamHandler,
    DisplayManager.DisplayListener {

    companion object {
        const val SYSTEM_CHANNEL_NAME = "dev.pocketjs.native_bridge/system"
        const val DISPLAY_METHOD_CHANNEL_NAME = "dev.pocketjs.native_bridge/external_display_methods"
        const val DISPLAY_EVENT_CHANNEL_NAME = "dev.pocketjs.native_bridge/external_display_events"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var systemChannel: MethodChannel? = null
    private var displayMethodChannel: MethodChannel? = null
    private var displayEventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null

    private var applicationContext: Context? = null
    private var activity: Activity? = null
    private var displayManager: DisplayManager? = null
    private var mediaRouter: MediaRouter? = null
    private var activityCallbacks: Application.ActivityLifecycleCallbacks? = null

    private var selectedDisplay: Display? = null
    private var selectedDisplayId: Int? = null
    private var displayState = DisplayState.UNAVAILABLE
    private var presentationRequestId: String? = null
    private var nativeControlState = NativeControlState()

    private var phoneFlutterView: FlutterView? = null
    private var flutterEngine: FlutterEngine? = null
    private var presentation: ExternalDisplayPresentation? = null
    private var phoneTouchpad: PocketDynamicTouchpadLayout? = null
    private var controllerPreview: PocketDynamicTouchpadLayout? = null
    private var restoring = false

    private val systemHandler = PocketSystemCapabilitiesHandler(
        contextProvider = { applicationContext },
        activityProvider = { activity },
    )
    private val hybridRouterBridge = PocketHybridRouterBridge(
        mainHandler = mainHandler,
        activityProvider = { activity },
    )

    private val mediaRouterCallback = object : MediaRouter.SimpleCallback() {
        override fun onRouteAdded(router: MediaRouter, info: MediaRouter.RouteInfo) = refreshDisplayState()
        override fun onRouteChanged(router: MediaRouter, info: MediaRouter.RouteInfo) = refreshDisplayState()
        override fun onRoutePresentationDisplayChanged(router: MediaRouter, info: MediaRouter.RouteInfo) = refreshDisplayState()
        override fun onRouteRemoved(router: MediaRouter, info: MediaRouter.RouteInfo) = refreshDisplayState()
        override fun onRouteSelected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) = refreshDisplayState()
        override fun onRouteUnselected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) = refreshDisplayState()
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        systemChannel = MethodChannel(binding.binaryMessenger, SYSTEM_CHANNEL_NAME).also {
            it.setMethodCallHandler { call, result -> systemHandler.handle(call, result) }
        }
        displayMethodChannel = MethodChannel(binding.binaryMessenger, DISPLAY_METHOD_CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
        displayEventChannel = EventChannel(binding.binaryMessenger, DISPLAY_EVENT_CHANNEL_NAME).also {
            it.setStreamHandler(this)
        }
        hybridRouterBridge.attach(binding.binaryMessenger)
        PocketNativeBridgeDirectBridge.attach(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        PocketNativeBridgeDirectBridge.detach(this)
        hideControllerPreview()
        eventSink = null
        detachFromActivity()
        hybridRouterBridge.detach()
        systemChannel?.setMethodCallHandler(null)
        displayMethodChannel?.setMethodCallHandler(null)
        displayEventChannel?.setStreamHandler(null)
        systemChannel = null
        displayMethodChannel = null
        displayEventChannel = null
        applicationContext = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attachToActivity(binding.activity)
    override fun onDetachedFromActivityForConfigChanges() = detachFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attachToActivity(binding.activity)
    override fun onDetachedFromActivity() = detachFromActivity()

    internal fun invokeSystemDirect(
        method: String,
        args: Map<String, Any?>,
        reply: (Map<String, Any?>) -> Unit,
    ): Boolean = systemHandler.invoke(method, args, reply)

    internal fun invokeDisplayDirect(
        method: String,
        args: Map<String, Any?>,
    ): Map<String, Any?> {
        return when (method) {
            "status" -> {
                synchronizeDisplayState(emitEvent = false)
                mapOf("ok" to true, "result" to statusSnapshot().toMap())
            }

            "selectTarget" -> {
                val targetId = args["targetId"] as? String
                if (targetId != null) selectTarget(targetId)
                mapOf("ok" to true, "result" to statusSnapshot().toMap())
            }

            "start" -> {
                val requestId = args["requestId"] as? String
                mapOf("ok" to true, "result" to startPresentation(requestId).toMap())
            }

            "stop" -> {
                val requestId = args["requestId"] as? String
                val status = if (requestId != null && requestId != presentationRequestId) {
                    statusSnapshot().toMap()
                } else {
                    stopPresentation(emitEvent = true).toMap()
                }
                mapOf("ok" to true, "result" to status)
            }

            "setControlState" -> {
                nativeControlState = NativeControlState.fromMap(args, nativeControlState)
                phoneTouchpad?.updateControlState(nativeControlState)
                controllerPreview?.updateControlState(nativeControlState)
                mapOf("ok" to true, "result" to mapOf("updated" to true))
            }

            "showControllerPreview" -> {
                showControllerPreview()
                mapOf("ok" to true, "result" to mapOf("visible" to true))
            }

            "hideControllerPreview" -> {
                hideControllerPreview()
                mapOf("ok" to true, "result" to mapOf("visible" to false))
            }

            else -> mapOf(
                "ok" to false,
                "error" to mapOf(
                    "code" to "unsupported_method",
                    "message" to "Unknown display method $method",
                ),
            )
        }
    }

    internal fun invokeRouterDirect(
        method: String,
        args: Map<String, Any?>,
    ): Map<String, Any?> = hybridRouterBridge.invokeDirect(method, args)

    internal fun replayDirectInitialState() {
        synchronizeDisplayState(emitEvent = false)
        PocketNativeBridgeDirectBridge.emitEvent(
            "display",
            buildMap<String, Any?> {
                put("type", "display")
                putAll(statusSnapshot().toMap())
            },
        )
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "status" -> {
                synchronizeDisplayState(emitEvent = false)
                result.success(statusSnapshot().toMap())
            }

            "selectTarget" -> {
                val targetId = call.arguments as? String
                if (targetId != null) selectTarget(targetId)
                result.success(statusSnapshot().toMap())
            }

            "start" -> {
                val requestId = (call.arguments as? Map<*, *>)?.get("requestId") as? String
                result.success(startPresentation(requestId).toMap())
            }

            "stop" -> {
                val requestId = (call.arguments as? Map<*, *>)?.get("requestId") as? String
                if (requestId != null && requestId != presentationRequestId) {
                    result.success(statusSnapshot().toMap())
                } else {
                    result.success(stopPresentation(emitEvent = true).toMap())
                }
            }

            "setControlState" -> {
                nativeControlState = NativeControlState.fromMap(call.arguments, nativeControlState)
                phoneTouchpad?.updateControlState(nativeControlState)
                controllerPreview?.updateControlState(nativeControlState)
                result.success(null)
            }

            "showControllerPreview" -> {
                showControllerPreview()
                result.success(null)
            }

            "hideControllerPreview" -> {
                hideControllerPreview()
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        synchronizeDisplayState(emitEvent = false)
        emitDisplayEvent(statusSnapshot())
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onDisplayAdded(displayId: Int) = refreshDisplayState()
    override fun onDisplayChanged(displayId: Int) = refreshDisplayState()
    override fun onDisplayRemoved(displayId: Int) = refreshDisplayState()

    private fun attachToActivity(newActivity: Activity) {
        if (activity === newActivity) {
            synchronizeDisplayState(emitEvent = true)
            return
        }
        detachFromActivity()
        activity = newActivity
        displayManager = newActivity.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        displayManager?.registerDisplayListener(this, mainHandler)
        mediaRouter = newActivity.getSystemService(Context.MEDIA_ROUTER_SERVICE) as? MediaRouter
        mediaRouter?.addCallback(MediaRouter.ROUTE_TYPE_LIVE_VIDEO, mediaRouterCallback)

        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(a: Activity, s: Bundle?) = Unit
            override fun onActivityStarted(a: Activity) = Unit
            override fun onActivityResumed(a: Activity) = Unit
            override fun onActivityPaused(a: Activity) = Unit
            override fun onActivitySaveInstanceState(a: Activity, b: Bundle) = Unit
            override fun onActivityStopped(a: Activity) {
                if (a === activity) {
                    hideControllerPreview()
                    stopPresentation(emitEvent = true)
                }
            }

            override fun onActivityDestroyed(a: Activity) {
                if (a === activity) {
                    hideControllerPreview()
                    stopPresentation(emitEvent = false)
                    displayState = DisplayState.UNAVAILABLE
                    selectedDisplay = null
                    selectedDisplayId = null
                }
            }
        }
        newActivity.application.registerActivityLifecycleCallbacks(callbacks)
        activityCallbacks = callbacks
        hybridRouterBridge.attachToActivity(newActivity)
        synchronizeDisplayState(emitEvent = true)
    }

    private fun detachFromActivity() {
        hybridRouterBridge.detachFromActivity()
        hideControllerPreview()
        stopPresentation(emitEvent = false)
        activityCallbacks?.let { activity?.application?.unregisterActivityLifecycleCallbacks(it) }
        activityCallbacks = null
        displayManager?.unregisterDisplayListener(this)
        displayManager = null
        mediaRouter?.removeCallback(mediaRouterCallback)
        mediaRouter = null
        activity = null
        selectedDisplay = null
        selectedDisplayId = null
        displayState = DisplayState.UNAVAILABLE
        presentationRequestId = null
        emitDisplayEvent(statusSnapshot())
    }

    private fun showControllerPreview() {
        if (controllerPreview != null) return
        val hostActivity = activity ?: return
        val content = hostActivity.findViewById<ViewGroup>(android.R.id.content) ?: return
        val preview = PocketDynamicTouchpadLayout(
            context = hostActivity,
            state = { nativeControlState },
            emit = { touch -> emitDisplayPayload(touch.toMap()) },
            emitAction = { action -> emitDisplayPayload(action.toMap()) },
            onStopRequest = { hideControllerPreview() },
        )
        content.addView(preview, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        preview.bringToFront()
        controllerPreview = preview
    }

    private fun hideControllerPreview() {
        val preview = controllerPreview ?: return
        emitDisplayPayload(
            PreviewLifecycleEvent("closed", nativeControlState.bridgeGeneration, SystemClock.uptimeMillis()).toMap(),
        )
        (preview.parent as? ViewGroup)?.removeView(preview)
        if (controllerPreview === preview) controllerPreview = null
    }

    private fun startPresentation(requestId: String? = null): ExternalDisplayStatus {
        synchronizeDisplayState(emitEvent = false)
        val hostActivity = activity ?: return statusSnapshot()
        val display = findPresentationDisplay()
        selectedDisplay = display
        selectedDisplayId = display?.displayId
        if (display == null) {
            displayState = DisplayState.UNAVAILABLE
            emitDisplayEvent(statusSnapshot())
            return statusSnapshot()
        }
        if (isPresenting()) {
            displayState = DisplayState.PRESENTING
            return statusSnapshot()
        }
        presentationRequestId = requestId
        val view = hostActivity.findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID)
            ?.takeIf { it.isAttachedToFlutterEngine() }
            ?: run {
                displayState = DisplayState.UNSUPPORTED
                emitDisplayEvent(statusSnapshot())
                return statusSnapshot()
            }
        val engine = view.getAttachedFlutterEngine() ?: run {
            displayState = DisplayState.UNSUPPORTED
            emitDisplayEvent(statusSnapshot())
            return statusSnapshot()
        }
        val touchpad = PocketDynamicTouchpadLayout(
            context = hostActivity,
            state = { nativeControlState },
            emit = { touch -> emitDisplayPayload(touch.toMap()) },
            emitAction = { action -> emitDisplayPayload(action.toMap()) },
            onStopRequest = { stopPresentation(emitEvent = true) },
        )
        val externalPresentation = ExternalDisplayPresentation(hostActivity, display, view).apply {
            setOnDismissListener { if (!restoring) stopPresentation(emitEvent = true) }
        }
        phoneFlutterView = view
        flutterEngine = engine
        phoneTouchpad = touchpad
        presentation = externalPresentation
        try {
            if (view.isAttachedToFlutterEngine()) view.detachFromFlutterEngine()
            (view.parent as? ViewGroup)?.removeView(view)
            hostActivity.setContentView(touchpad)
            externalPresentation.show()
            view.attachToFlutterEngine(engine)
            displayState = DisplayState.PRESENTING
            emitDisplayEvent(statusSnapshot())
        } catch (_: Throwable) {
            stopPresentation(emitEvent = false)
            displayState = DisplayState.UNSUPPORTED
            presentationRequestId = requestId
            emitDisplayEvent(statusSnapshot())
        }
        return statusSnapshot()
    }

    private fun stopPresentation(emitEvent: Boolean): ExternalDisplayStatus {
        hideControllerPreview()
        val hostActivity = activity
        val view = phoneFlutterView
        val engine = flutterEngine
        val activePresentation = presentation
        if (activePresentation == null && phoneTouchpad == null) {
            presentationRequestId = null
            synchronizeIdleState(preferPhone = true)
            val status = statusSnapshot()
            if (emitEvent) emitDisplayEvent(status)
            return status
        }
        if (restoring) return statusSnapshot()
        restoring = true
        try {
            if (view != null && view.isAttachedToFlutterEngine()) view.detachFromFlutterEngine()
            (view?.parent as? ViewGroup)?.removeView(view)
            activePresentation?.setOnDismissListener(null)
            if (activePresentation?.isShowing == true) activePresentation.dismiss()
            presentation = null
            phoneTouchpad = null
            if (hostActivity != null && view != null && engine != null && !hostActivity.isFinishing && !hostActivity.isDestroyed) {
                hostActivity.setContentView(view)
                if (!view.isAttachedToFlutterEngine()) view.attachToFlutterEngine(engine)
            }
        } finally {
            phoneFlutterView = null
            flutterEngine = null
            restoring = false
            presentationRequestId = null
        }
        synchronizeIdleState(preferPhone = hostActivity != null && view != null)
        val status = statusSnapshot()
        if (emitEvent) emitDisplayEvent(status)
        return status
    }

    private fun refreshDisplayState() = synchronizeDisplayState(emitEvent = true)

    private fun selectTarget(targetId: String): Boolean {
        synchronizeDisplayState(emitEvent = false)
        val currentTargetId = selectedDisplay?.takeIf { it.isValid }?.let(::displayTargetId)
        if (!canSelectExternalDisplayTarget(isPresenting(), currentTargetId, targetId)) return false
        val display = findPresentationDisplays().firstOrNull { displayTargetId(it) == targetId } ?: return false
        selectedDisplayId = display.displayId
        selectedDisplay = display
        if (!isPresenting()) {
            displayState = DisplayState.AVAILABLE
            presentationRequestId = null
        }
        emitDisplayEvent(statusSnapshot())
        return true
    }

    private fun synchronizeDisplayState(emitEvent: Boolean) {
        val presentingId = selectedDisplay?.displayId
        val display = findPresentationDisplay()
        if (isPresenting()) {
            if (display == null || presentingId != display.displayId) {
                stopPresentation(emitEvent = false)
                selectedDisplay = display
                displayState = if (display == null) DisplayState.UNAVAILABLE else DisplayState.PHONE
            } else {
                selectedDisplay = display
                displayState = DisplayState.PRESENTING
            }
        } else {
            selectedDisplay = display
            if (display == null) {
                displayState = DisplayState.UNAVAILABLE
                presentationRequestId = null
            } else if (displayState != DisplayState.PHONE && displayState != DisplayState.UNSUPPORTED) {
                displayState = DisplayState.AVAILABLE
            }
        }
        if (emitEvent) emitDisplayEvent(statusSnapshot())
    }

    private fun synchronizeIdleState(preferPhone: Boolean) {
        selectedDisplay = findPresentationDisplay()
        displayState = when {
            selectedDisplay == null -> DisplayState.UNAVAILABLE
            preferPhone -> DisplayState.PHONE
            else -> DisplayState.AVAILABLE
        }
    }

    private fun statusSnapshot(): ExternalDisplayStatus {
        val presenting = isPresenting()
        val displays = findPresentationDisplays()
        val targets = displays.map { d ->
            ExternalDisplayTarget(displayTargetId(d), d.name.trim().ifEmpty { "Display ${d.displayId}" })
        }
        val selection = reconcileExternalDisplaySelection(
            selectedDisplayId?.let { "android-display-$it" },
            selectedDisplay?.takeIf { it.isValid }?.let(::displayTargetId),
            targets,
        )
        val byId = displays.associateBy(::displayTargetId)
        selectedDisplayId = selection.selectedTargetId?.let(byId::get)?.displayId
        selectedDisplay = selection.activeTargetId?.let(byId::get)
        return ExternalDisplayStatus(
            state = if (presenting) DisplayState.PRESENTING else displayState,
            available = targets.isNotEmpty(),
            presenting = presenting,
            targets = targets,
            selectedTargetId = selection.selectedTargetId,
            requestId = presentationRequestId,
        )
    }

    private fun emitDisplayPayload(payload: Map<String, Any?>) {
        eventSink?.success(payload)
        PocketNativeBridgeDirectBridge.emitEvent("display", payload)
    }

    private fun emitDisplayEvent(status: ExternalDisplayStatus) {
        emitDisplayPayload(
            buildMap<String, Any?> {
                put("type", "display")
                putAll(status.toMap())
            },
        )
    }

    private fun findPresentationDisplays(): List<Display> {
        val manager = displayManager ?: return emptyList()
        val presentationDisplays = manager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
            .filter { it.displayId != Display.DEFAULT_DISPLAY && it.isValid }
        val flagged = manager.getDisplays().filter {
            it.displayId != Display.DEFAULT_DISPLAY && it.isValid && (it.flags and Display.FLAG_PRESENTATION != 0)
        }
        val routed = mediaRouter?.getSelectedRoute(MediaRouter.ROUTE_TYPE_LIVE_VIDEO)
            ?.presentationDisplay
            ?.takeIf { it.displayId != Display.DEFAULT_DISPLAY && it.isValid }
            ?.let(::listOf)
            .orEmpty()
        return (presentationDisplays + flagged + routed).distinctBy(Display::getDisplayId).sortedBy(Display::getDisplayId)
    }

    private fun findPresentationDisplay(): Display? {
        val displays = findPresentationDisplays()
        val targets = displays.map { ExternalDisplayTarget(displayTargetId(it), it.name) }
        val targetId = resolveExternalDisplayStartTargetId(
            selectedDisplayId?.let { "android-display-$it" },
            selectedDisplay?.let(::displayTargetId),
            targets,
        )
        return targetId?.let { id -> displays.firstOrNull { displayTargetId(it) == id } }
    }

    private fun displayTargetId(display: Display): String = "android-display-${display.displayId}"
    private fun isPresenting(): Boolean = presentation != null && phoneFlutterView != null

    private class ExternalDisplayPresentation(
        context: Context,
        display: Display,
        private val flutterView: FlutterView,
    ) : Presentation(context, display) {
        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            @Suppress("DEPRECATION")
            window?.decorView?.systemUiVisibility =
                View.SYSTEM_UI_FLAG_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                    View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            setContentView(
                flutterView,
                ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
            )
        }
    }
}
