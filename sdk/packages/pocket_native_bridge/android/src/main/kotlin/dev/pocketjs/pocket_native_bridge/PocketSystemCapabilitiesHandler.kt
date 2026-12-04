package dev.pocketjs.pocket_native_bridge

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result

internal class PocketSystemCapabilitiesHandler(
    private val contextProvider: () -> Context?,
    private val activityProvider: () -> Activity?,
) {
    fun handle(call: MethodCall, result: Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any?, Any?>()
        if (!invoke(call.method, args) { payload -> result.success(payload) }) {
            result.notImplemented()
        }
    }

    fun invoke(method: String, args: Map<*, *>, reply: (Map<String, Any?>) -> Unit): Boolean {
        when (method) {
            "deviceInfo" -> {
                val isEmulator = Build.FINGERPRINT.contains("generic") ||
                    Build.MODEL.contains("Emulator") ||
                    Build.MODEL.contains("Android SDK built for")
                reply(
                    mapOf(
                        "available" to true,
                        "platform" to "android",
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                        "systemName" to "Android",
                        "systemVersion" to Build.VERSION.RELEASE,
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "isPhysicalDevice" to !isEmulator,
                    ),
                )
                return true
            }

            "openUrl" -> {
                val rawUrl = args["url"] as? String
                val activity = activityProvider()
                val ctx = activity ?: contextProvider()
                if (rawUrl.isNullOrBlank() || ctx == null) {
                    reply(mapOf("opened" to false, "available" to (ctx != null)))
                    return true
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                        if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    ctx.startActivity(intent)
                    reply(mapOf("opened" to true, "available" to true, "url" to rawUrl))
                } catch (_: Throwable) {
                    reply(mapOf("opened" to false, "available" to true, "url" to rawUrl))
                }
                return true
            }

            "share" -> {
                val parts = listOfNotNull(args["text"] as? String, args["url"] as? String)
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                val title = (args["title"] as? String)?.trim()
                val effectiveBody = parts.joinToString("\n").ifEmpty { title.orEmpty() }
                val activity = activityProvider()
                val ctx = activity ?: contextProvider()
                if (effectiveBody.isEmpty() || ctx == null) {
                    reply(mapOf("shared" to false, "available" to (ctx != null)))
                    return true
                }
                val sendIntent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, effectiveBody)
                    if (!title.isNullOrEmpty()) putExtra(Intent.EXTRA_SUBJECT, title)
                }
                val chooser = Intent.createChooser(sendIntent, title?.takeIf { it.isNotEmpty() } ?: "Share").apply {
                    if (activity == null) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                try {
                    ctx.startActivity(chooser)
                    reply(mapOf("shared" to true, "available" to true))
                } catch (_: Throwable) {
                    reply(mapOf("shared" to false, "available" to true))
                }
                return true
            }

            "alert" -> {
                val hostActivity = activityProvider()
                if (hostActivity == null || hostActivity.isFinishing || hostActivity.isDestroyed) {
                    reply(mapOf("dismissed" to true, "available" to false, "selectedIndex" to -1))
                    return true
                }
                val title = (args["title"] as? String) ?: "Alert"
                val message = args["message"] as? String
                val actions = (args["actions"] as? List<*>)?.filterIsInstance<String>()
                    ?.filter { it.isNotBlank() }
                    ?.ifEmpty { listOf("OK") }
                    ?: listOf("OK")
                var answered = false
                fun sendReply(payload: Map<String, Any?>) {
                    if (!answered) {
                        answered = true
                        reply(payload)
                    }
                }
                val builder = AlertDialog.Builder(hostActivity).setTitle(title)
                if (!message.isNullOrBlank()) builder.setMessage(message)
                actions.forEachIndexed { index, label ->
                    when (index) {
                        0 -> builder.setPositiveButton(label) { _, _ ->
                            sendReply(mapOf("dismissed" to false, "available" to true, "selectedIndex" to 0, "selectedLabel" to label))
                        }
                        1 -> builder.setNegativeButton(label) { _, _ ->
                            sendReply(mapOf("dismissed" to false, "available" to true, "selectedIndex" to 1, "selectedLabel" to label))
                        }
                        2 -> builder.setNeutralButton(label) { _, _ ->
                            sendReply(mapOf("dismissed" to false, "available" to true, "selectedIndex" to 2, "selectedLabel" to label))
                        }
                    }
                }
                builder.setOnCancelListener {
                    sendReply(mapOf("dismissed" to true, "available" to true, "selectedIndex" to -1))
                }
                builder.show()
                return true
            }

            else -> return false
        }
    }
}
