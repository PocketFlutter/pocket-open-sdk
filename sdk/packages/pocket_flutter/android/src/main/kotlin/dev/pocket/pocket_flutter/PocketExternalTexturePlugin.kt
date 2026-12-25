package dev.pocket.pocket_flutter

import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.min

/**
 * Thin Android `FlutterTexture` (`SurfaceProducer`) shell forwarding all `PK3G`
 * rendering to the unified Rust `wgpu` core inside `libpocket_flutter.so`
 * (Vulkan / OpenGL ES, with seamless CPU fallback when headless).
 */
class PocketExternalTexturePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private class ProducerSession(
        val textureId: Long,
        val rustSurfaceId: Long,
        val producer: TextureRegistry.SurfaceProducer,
        var width: Int,
        var height: Int,
        var directRgba: ByteBuffer,
        var bitmap: Bitmap,
        @Volatile var disposed: Boolean = false,
    )

    private var textureRegistry: TextureRegistry? = null
    private var channel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var renderThread: HandlerThread? = null
    private var renderHandler: Handler? = null

    @Volatile private var backendCode: Int = 0
    @Volatile private var backendName: String = "none"
    @Volatile private var deviceName: String = "unavailable"
    @Volatile private var isParavirtual: Boolean = false
    @Volatile private var backendProbed: Boolean = false

    private val sessions = ConcurrentHashMap<Long, ProducerSession>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textureRegistry = binding.textureRegistry
        val thread = HandlerThread("PocketThreeRTWgpuAndroid").also { it.start() }
        renderThread = thread
        renderHandler = Handler(thread.looper)

        val methodChannel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME)
        methodChannel.setMethodCallHandler(this)
        channel = methodChannel
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null

        val active = ArrayList(sessions.values)
        sessions.clear()
        for (session in active) {
            session.disposed = true
            if (nativeLoaded && session.rustSurfaceId != 0L) {
                nativeDestroySurface(session.rustSurfaceId)
            }
            try {
                session.bitmap.recycle()
            } catch (_: Throwable) {
            }
            try {
                session.producer.release()
            } catch (_: Throwable) {
            }
        }

        renderThread?.quitSafely()
        renderThread = null
        renderHandler = null
        textureRegistry = null
        backendProbed = false
        backendCode = 0
        backendName = "none"
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any?, Any?>()
        when (call.method) {
            "getBackend" -> handleGetBackend(result)
            "createTexture" -> handleCreateTexture(args, result)
            "resizeTexture" -> handleResizeTexture(args, result)
            "submitFrame" -> handleSubmitFrame(args, result)
            "disposeTexture" -> handleDisposeTexture(args, result)
            else -> result.notImplemented()
        }
    }

    private fun ensureBackendProbed() {
        if (backendProbed) return
        if (!nativeLoaded) {
            backendCode = 0
            backendName = "none"
            deviceName = "unavailable"
            isParavirtual = detectEmulatorBuild()
            backendProbed = true
            return
        }
        val raw = try {
            nativeQueryBackend()
        } catch (_: Throwable) {
            null
        }
        val parts = raw?.split("|", limit = 3)
        if (parts != null && parts.size == 3 && parts[0] != "none") {
            backendName = parts[0]
            backendCode = backendNameToCode(parts[0])
            isParavirtual = parts[1] == "1" || detectEmulatorBuild()
            deviceName = parts[2].ifEmpty { backendName }
        } else {
            backendCode = 0
            backendName = "none"
            deviceName = "unavailable"
            isParavirtual = detectEmulatorBuild()
        }
        backendProbed = true
    }

    private fun ensureBackendBlocking(): Boolean {
        if (backendProbed) return backendCode != 0
        val worker = renderHandler ?: return false
        val latch = CountDownLatch(1)
        worker.post {
            ensureBackendProbed()
            latch.countDown()
        }
        latch.await(3, TimeUnit.SECONDS)
        return backendCode != 0
    }

    private fun handleGetBackend(result: MethodChannel.Result) {
        val worker = renderHandler
        if (worker == null) {
            result.success(mapOf("backend" to "none", "deviceName" to "unavailable", "isParavirtual" to false))
            return
        }
        worker.post {
            ensureBackendProbed()
            val payload = mapOf(
                "backend" to backendName,
                "deviceName" to deviceName,
                "isParavirtual" to isParavirtual,
            )
            mainHandler.post { result.success(payload) }
        }
    }

    private fun handleCreateTexture(args: Map<*, *>, result: MethodChannel.Result) {
        val registry = textureRegistry
        if (registry == null || renderHandler == null || !ensureBackendBlocking()) {
            result.error("gpu_unavailable", "Rust wgpu Android backend unavailable", null)
            return
        }
        val rawW = (args["width"] as? Number)?.toInt() ?: 0
        val rawH = (args["height"] as? Number)?.toInt() ?: 0
        if (rawW <= 0 || rawH <= 0) {
            result.error("invalid_argument", "width and height must be positive integers", null)
            return
        }
        val width = min(rawW, MAX_TEXTURE_DIM)
        val height = min(rawH, MAX_TEXTURE_DIM)
        val buffers = ((args["bufferCount"] as? Number)?.toInt() ?: 3).coerceIn(2, 3)

        val rustSurfaceId = nativeCreateSurface(width, height, backendCode, buffers)
        if (rustSurfaceId <= 0L) {
            result.error("surface_create_failed", "Failed to create Rust wgpu surface", null)
            return
        }
        val producer = try {
            registry.createSurfaceProducer()
        } catch (err: Throwable) {
            nativeDestroySurface(rustSurfaceId)
            result.error("surface_producer_failed", err.message ?: "SurfaceProducer failed", null)
            return
        }
        producer.setSize(width, height)
        val textureId = producer.id()
        val session = ProducerSession(
            textureId = textureId,
            rustSurfaceId = rustSurfaceId,
            producer = producer,
            width = width,
            height = height,
            directRgba = ByteBuffer.allocateDirect(width * height * 4),
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888),
        )
        sessions[textureId] = session
        result.success(
            mapOf(
                "textureId" to textureId,
                "width" to width,
                "height" to height,
                "backend" to backendName,
                "nativeHandle" to rustSurfaceId,
                "surfaceId" to rustSurfaceId,
            ),
        )
    }

    private fun handleResizeTexture(args: Map<*, *>, result: MethodChannel.Result) {
        val textureId = (args["textureId"] as? Number)?.toLong()
        val rawW = (args["width"] as? Number)?.toInt() ?: 0
        val rawH = (args["height"] as? Number)?.toInt() ?: 0
        val worker = renderHandler
        if (textureId == null || rawW <= 0 || rawH <= 0 || worker == null) {
            result.error("invalid_argument", "Valid textureId, width, and height required", null)
            return
        }
        val session = sessions[textureId]
        if (session == null || session.disposed) {
            result.error("texture_not_found", "Unknown external textureId $textureId", null)
            return
        }
        val width = min(rawW, MAX_TEXTURE_DIM)
        val height = min(rawH, MAX_TEXTURE_DIM)
        session.producer.setSize(width, height)

        worker.post {
            val rc = nativeResizeSurface(session.rustSurfaceId, width, height)
            if (rc == 0 && !session.disposed) {
                session.width = width
                session.height = height
                session.directRgba = ByteBuffer.allocateDirect(width * height * 4)
                val oldBmp = session.bitmap
                session.bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                try {
                    oldBmp.recycle()
                } catch (_: Throwable) {
                }
            }
            mainHandler.post {
                if (rc == 0) {
                    result.success(
                        mapOf(
                            "textureId" to textureId,
                            "width" to width,
                            "height" to height,
                            "backend" to backendName,
                            "nativeHandle" to session.rustSurfaceId,
                            "surfaceId" to session.rustSurfaceId,
                        ),
                    )
                } else {
                    result.error("texture_resize_failed", "Failed to resize Rust wgpu surface", null)
                }
            }
        }
    }

    private fun handleSubmitFrame(args: Map<*, *>, result: MethodChannel.Result) {
        val textureId = (args["textureId"] as? Number)?.toLong()
        val packetBytes = (args["packetBytes"] ?: args["packet"]) as? ByteArray
        val worker = renderHandler
        if (textureId == null || packetBytes == null || packetBytes.isEmpty() || worker == null) {
            result.success(failedSubmitPayload())
            return
        }
        val session = sessions[textureId]
        if (session == null || session.disposed) {
            result.success(failedSubmitPayload())
            return
        }
        val surface = try {
            session.producer.surface
        } catch (_: Throwable) {
            null
        }
        if (surface == null || !surface.isValid) {
            result.success(failedSubmitPayload())
            return
        }

        worker.post {
            if (session.disposed) {
                mainHandler.post { result.success(failedSubmitPayload()) }
                return@post
            }
            val startNs = System.nanoTime()
            val stats = LongArray(6)
            val rc = nativeSubmitFrame(session.rustSurfaceId, packetBytes, session.directRgba, stats)
            val gpuMs = (System.nanoTime() - startNs) / 1_000_000.0
            if (rc != 0) {
                mainHandler.post { result.success(failedSubmitPayload()) }
                return@post
            }

            session.directRgba.rewind()
            session.bitmap.copyPixelsFromBuffer(session.directRgba)
            var presented = false
            try {
                val canvas = surface.lockCanvas(null)
                try {
                    canvas.drawBitmap(session.bitmap, 0f, 0f, null)
                } finally {
                    surface.unlockCanvasAndPost(canvas)
                }
                presented = true
            } catch (_: Throwable) {
            }

            mainHandler.post {
                if (presented && !session.disposed) {
                    try {
                        session.producer.scheduleFrame()
                    } catch (_: Throwable) {
                    }
                }
                result.success(
                    mapOf(
                        "ok" to presented,
                        "gpuFrameMs" to gpuMs,
                        "drawCalls" to stats[4].toInt(),
                        "triangles" to stats[5].toInt(),
                        "trianglesSubmitted" to stats[5].toInt(),
                        "activeBackend" to backendCodeToName(stats[0].toInt()),
                        "usedCpuFallback" to (stats[1] != 0L),
                        "frameIndex" to stats[2],
                        "fenceValue" to stats[3],
                    ),
                )
            }
        }
    }

    private fun handleDisposeTexture(args: Map<*, *>, result: MethodChannel.Result) {
        val textureId = (args["textureId"] as? Number)?.toLong()
        if (textureId == null) {
            result.success(null)
            return
        }
        val removed = sessions.remove(textureId)
        if (removed == null) {
            result.success(null)
            return
        }
        removed.disposed = true
        val worker = renderHandler
        if (worker != null) {
            worker.post {
                if (nativeLoaded && removed.rustSurfaceId != 0L) {
                    nativeDestroySurface(removed.rustSurfaceId)
                }
                try {
                    removed.bitmap.recycle()
                } catch (_: Throwable) {
                }
                mainHandler.post {
                    try {
                        removed.producer.release()
                    } catch (_: Throwable) {
                    }
                    result.success(null)
                }
            }
        } else {
            try {
                removed.producer.release()
            } catch (_: Throwable) {
            }
            result.success(null)
        }
    }

    private fun failedSubmitPayload(): Map<String, Any> = mapOf(
        "ok" to false,
        "gpuFrameMs" to 0.0,
        "drawCalls" to 0,
        "triangles" to 0,
        "trianglesSubmitted" to 0,
    )

    private external fun nativeQueryBackend(): String?
    private external fun nativeCreateSurface(width: Int, height: Int, backend: Int, bufferCount: Int): Long
    private external fun nativeResizeSurface(surfaceId: Long, width: Int, height: Int): Int
    private external fun nativeSubmitFrame(
        surfaceId: Long,
        packetBytes: ByteArray,
        outRgbaDirectBuffer: ByteBuffer,
        outStats: LongArray,
    ): Int
    private external fun nativeDestroySurface(surfaceId: Long): Int

    companion object {
        private const val CHANNEL_NAME = "pocket_flutter/external_texture"
        private const val MAX_TEXTURE_DIM = 4096

        private val nativeLoaded: Boolean = try {
            System.loadLibrary("pocket_flutter")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }

        private fun backendNameToCode(name: String): Int = when (name.lowercase()) {
            "metal" -> 1
            "vulkan" -> 2
            "dx12" -> 3
            "opengl" -> 4
            "ohos" -> 5
            else -> 0
        }

        private fun backendCodeToName(code: Int): String = when (code) {
            1 -> "metal"
            2 -> "vulkan"
            3 -> "dx12"
            4 -> "opengl"
            5 -> "ohos"
            else -> "none"
        }

        private fun detectEmulatorBuild(): Boolean {
            val fp = Build.FINGERPRINT.lowercase()
            val hw = Build.HARDWARE.lowercase()
            val model = Build.MODEL.lowercase()
            return fp.contains("generic") ||
                fp.contains("emulator") ||
                hw.contains("goldfish") ||
                hw.contains("ranchu") ||
                hw.contains("cuttlefish") ||
                model.contains("sdk_gphone") ||
                model.contains("emulator")
        }
    }
}
